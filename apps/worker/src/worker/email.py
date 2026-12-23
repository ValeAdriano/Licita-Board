import smtplib
import ssl
from dataclasses import dataclass
from email.message import EmailMessage
from typing import Protocol

from worker.settings import Settings


@dataclass(frozen=True)
class Mensagem:
    para: str
    assunto: str
    texto: str
    html: str | None = None


class Enviador(Protocol):
    def enviar(self, msg: Mensagem) -> None: ...


class EnviadorSmtp:
    """SMTP simples: Mailpit em dev, provedor transacional via SMTP em prod. Texto com HTML opcional."""

    def __init__(self, settings: Settings) -> None:
        self._s = settings

    def enviar(self, msg: Mensagem) -> None:
        email = EmailMessage()
        email["From"] = self._s.email_remetente
        email["To"] = msg.para
        email["Subject"] = msg.assunto
        email.set_content(msg.texto)
        if msg.html is not None:
            email.add_alternative(msg.html, subtype="html")
        with smtplib.SMTP(self._s.smtp_host, self._s.smtp_port, timeout=15) as smtp:
            if self._s.smtp_starttls:
                smtp.starttls(context=ssl.create_default_context())  # confere o certificado
            if self._s.smtp_usuario:
                smtp.login(self._s.smtp_usuario, self._s.smtp_senha.get_secret_value())
            smtp.send_message(email)


_EVENTOS = {
    "senha_alterada": "a senha da sua conta foi alterada",
    "acesso_redefinido": "o acesso da sua conta foi redefinido por um administrador",
    "autenticador_cadastrado": "um autenticador foi cadastrado na sua conta",
    "autenticador_removido": "o autenticador da sua conta foi removido",
    "login_novo": "houve um acesso à sua conta a partir de um endereço novo",
    "dispositivo_push_cadastrado": "um dispositivo foi cadastrado para receber alertas da conta",
}


def mensagem_recuperacao(para: str, link: str) -> Mensagem:
    # Sem nome nem dado da conta (o nome pode ter sido definido por terceiros, T3.1); o link expira
    # em 30 min e serve uma vez.
    texto = (
        "Olá.\n\n"
        "Recebemos um pedido para redefinir a senha da sua conta no VV Licitações.\n"
        "Para criar uma senha nova, abra o link abaixo (vale por 30 minutos e uma única vez):\n\n"
        f"{link}\n\n"
        "Se não foi você, ignore este e-mail: sua senha continua a mesma.\n"
    )
    return Mensagem(para=para, assunto="Redefinição de senha · VV Licitações", texto=texto)


def mensagem_alerta(para: str, eventos: list[str]) -> Mensagem | None:
    linhas = [f"- {_EVENTOS[e]}" for e in dict.fromkeys(eventos) if e in _EVENTOS]
    if not linhas:
        return None
    texto = (
        "Agora há pouco:\n"
        + "\n".join(linhas)
        + "\n\nSe foi você, nada a fazer. Se não foi, redefina sua senha e avise o administrador "
        "da sua empresa imediatamente.\n"
    )
    return Mensagem(para=para, assunto="Alerta de segurança · VV Licitações", texto=texto)


_OPERACIONAL = {
    "pesquisa_perdida": "a pesquisa de editais não executou no horário previsto",
    "pesquisa_falhou": "uma execução da pesquisa de editais travou ou falhou",
    "fonte_indisponivel": "uma fonte de editais ficou indisponível",
}


def mensagem_operacional(para: str, codigo: str, fonte: str, app_url: str) -> Mensagem | None:
    """Aviso ao SUPERADMIN sem texto livre: código fixo e o slug da fonte."""
    if codigo not in _OPERACIONAL:
        return None
    texto = (
        f"Atenção: {_OPERACIONAL[codigo]} (fonte: {fonte}).\n\n"
        f"Veja o painel de cobertura: {app_url.rstrip('/')}/plataforma/cobertura\n"
        "Enquanto a fonte estiver com problema, oportunidades novas podem estar faltando.\n"
    )
    return Mensagem(para=para, assunto="Pesquisa de editais · atenção · VV Licitações", texto=texto)


_ROTULO_MARCO = {
    "D-1": "vence amanhã",
    "D0": "vence hoje",
    "escalonado": "está sem andamento",
    "perdido": "foi perdido",
}


_AVISO_SESSAO = {
    "sessao": "o prazo para manifestar intenção de recurso está correndo na sessão",
    "abertura": "a sessão de disputa abre em instantes",
}


def mensagem_sessao(
    para: str, orgao: str, marco: str, acompanhamento: str, app_url: str
) -> Mensagem:
    """Reserva de quem não tem push (spec 09 §6). Sem data: a contagem certa está na tela, e a da agenda pode estar sendo recalculada."""
    return Mensagem(
        para=para,
        assunto="Sessão em andamento · VV Licitações",
        texto=(
            f"Atenção: {_AVISO_SESSAO[marco]} ({orgao}).\n\n"
            f"Abra o modo sessão: {app_url.rstrip('/')}/agenda/acompanhamentos/{acompanhamento}/sessao\n"
            "O sistema não manifesta nada no portal: a manifestação é feita por você, lá.\n"
        ),
    )


def mensagem_agenda(
    para: str, tipo: str, orgao: str, marco: str, limite: str, acompanhamento: str, app_url: str
) -> Mensagem:
    """Aviso de prazo da agenda. Órgão e tipo são dado público/fixo; o link leva ao app (a sessão decide o acesso)."""
    texto = (
        f"Atenção: o prazo de {tipo} ({orgao}) {_ROTULO_MARCO.get(marco, 'está próximo')}.\n"
        f"Limite: {limite} (horário de Brasília).\n\n"
        f"Abra no VV Licitações: {app_url.rstrip('/')}/agenda/acompanhamentos/{acompanhamento}\n"
        "Confira sempre o edital: os prazos seguem regras ainda em validação pelo jurídico.\n"
    )
    return Mensagem(
        para=para,
        assunto=f"Prazo {_ROTULO_MARCO.get(marco, 'próximo')} · VV Licitações",
        texto=texto,
    )
