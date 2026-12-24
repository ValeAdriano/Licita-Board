"""Conferência da habilitação da concorrente (Fase 10, 10.4): puro, sem banco, IA nem relógio.

Usa o serviço único do checklist (3.5), com a data da SESSÃO no lugar de hoje: o que importa é se o
documento valia naquele dia. Na dúvida nunca acusa a concorrente: sem data da sessão ou sem
validade, depende de conferência.
"""

from datetime import date
from decimal import ROUND_CEILING, ROUND_FLOOR, Decimal

from worker.rules.checklist_documental import (
    DocumentoEmpresa,
    Exigencia,
    Situacao,
    checklist_documental,
)
from worker.rules.comparacao import Requisito, Valor, comparar

# ⚖️ VALIDAR JURÍDICO: LC 123/2006, art. 43, §1º. Só avisa; não muda a situação.
AVISO_ME_EPP = (
    "Se a concorrente for ME/EPP, a lei admite regularização fiscal e trabalhista posterior. "
    "A CONFIRMAR com o jurídico antes de usar como motivo de recurso."
)


def documento(
    exigencia: Exigencia,
    apresentado: bool,
    validade: date | None,
    sem_vencimento: bool,
    sessao: date | None,
) -> tuple[Situacao, str | None]:
    if not apresentado:
        situacao = Situacao.AUSENTE
    elif sessao is None and not sem_vencimento:
        return Situacao.DEPENDE_CONFERENCIA, "Confirme a data da sessão no acompanhamento."
    else:
        doc = DocumentoEmpresa(exigencia.tipo, validade, sem_vencimento)
        situacao = checklist_documental([exigencia], [doc], sessao or date.min, sessao)[0].situacao
    falha = situacao in {Situacao.AUSENTE, Situacao.VENCIDO}
    return situacao, AVISO_ME_EPP if falha and exigencia.regularidade_fiscal else None


def numero(
    numerador: Decimal, denominador: Decimal, limite: Decimal, *, maximo: bool = False
) -> tuple[str, Decimal | None]:
    """Compara sem arredondar; o valor mostrado vai para o lado da falha (0,99996 não vira 1)."""
    if denominador <= 0:
        return "depende_conferencia", None
    alvo = limite * denominador
    atende = numerador <= alvo if maximo else numerador >= alvo
    lado = ROUND_CEILING if maximo else ROUND_FLOOR
    apurado = (numerador / denominador).quantize(Decimal("0.0001"), rounding=lado)
    return "atende" if atende else "nao_atende", apurado


def produto(
    requisito: Requisito, oferta: Valor, *, citacao_edital_ok: bool
) -> tuple[str, str | None]:
    """Produto dela contra o requisito, com as regras do nosso. Na dúvida nunca acusa."""
    if not citacao_edital_ok:
        return (
            "depende_conferencia",
            "Citação do edital não encontrada no texto: confira o requisito na análise técnica.",
        )
    cumpre, motivo = comparar(requisito, oferta)
    if cumpre is None:
        return "depende_conferencia", f"Não deu para comparar: {motivo}."
    if not cumpre and not requisito.obrigatorio:
        return (
            "depende_conferencia",
            "Não cumpre, mas o requisito está marcado como opcional na análise técnica.",
        )
    if not cumpre and requisito.operador == "contem":
        return (
            "depende_conferencia",
            "O que ela informou não traz a expressão do edital: confira se é equivalente.",
        )
    return "atende" if cumpre else "nao_atende", None
