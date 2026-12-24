import { useState } from 'react'
import { chamar } from '../../api/cliente'
import { AreaTexto, Aviso, Botao, Campo, Etiqueta, Legenda } from '../../ui'
import { useEnvio } from '../acesso/conta/useEnvio'
import { useReautenticacao } from '../acesso/useReautenticacao'
import { dataHoraSP } from '../agenda/comum'
import type { DadosPreco, LinhaPreco, Precificacao } from './Calculadora'
import { ehDecimal, paraCampo, paraDecimal, pct, reais } from './formato'

export type TipoCenario = 'inicial' | 'alvo' | 'minimo_autorizado' | 'pos_negociacao'
export interface Cenario {
  id: string; tipo: TipoCenario; precoInformado: string; origem: 'manual' | 'preco_aprovado' | 'resultado'; observacao: string | null; melhorOferta: string | null
  precoUnit: string | null; total: string | null; margemBruta: string | null; margemLiquida: string | null; diferencaEstimado: string | null
  abaixoDoMinimo: boolean | null; abaixoDoAutorizado: boolean | null; riscoInexequivel: string | null; empateFicto: string | null; empateLimite: string | null
  cobreMelhorOferta: boolean | null; erroCalculo: string | null; calculadoEm: string | null
  aprovadoEm: string | null; aprovadoPor: string | null; justificativaAbaixo: string | null; aprovacaoDerrubada: boolean
}

const CENARIOS: { tipo: TipoCenario; nome: string; para: string }[] = [
  { tipo: 'inicial', nome: 'Preço inicial', para: 'O preço da proposta cadastrada. É preenchido quando o preço é aprovado.' },
  { tipo: 'alvo', nome: 'Preço-alvo', para: 'Onde a empresa quer fechar.' },
  { tipo: 'minimo_autorizado', nome: 'Mínimo autorizado', para: 'O limite de quem opera a disputa. Só vale depois de aprovado. O sistema não dá lances.' },
  { tipo: 'pos_negociacao', nome: 'Após a negociação', para: 'O preço fechado com o órgão. Depois de aprovado, vale para a proposta final.' },
]

// Cenários (spec 07 §9): os mesmos custos com outro preço unitário. Todos os números vêm calculados do worker.
export function Cenarios({ empresaId, p, cenarios, linhas, valorFinalResultado, podeEditar, podeAprovar, aoMudar }: {
  empresaId: string; p: Precificacao; cenarios: Cenario[]; linhas: LinhaPreco[]; valorFinalResultado: DadosPreco['valorFinalResultado']; podeEditar: boolean; podeAprovar: boolean; aoMudar: () => void
}) {
  const [editando, setEditando] = useState<TipoCenario | null>(null)
  const pronto = p.calculadoEm !== null && p.erroCalculo === null
  return (
    <section className="flex flex-col gap-4 rounded-xl bg-primary p-4 shadow-xs ring-1 ring-secondary md:p-6" aria-labelledby="h-cen">
      <h2 id="h-cen">Cenários de preço</h2>
      <Legenda>Mesmos custos, outro preço por unidade. Mudar um custo recalcula os quatro e derruba a aprovação do mínimo autorizado e do preço negociado.</Legenda>
      {p.cenariosForaDeOrdem && pronto ? <Aviso tipo="atencao" texto="Cenários fora da ordem esperada: inicial, alvo e mínimo autorizado, do maior para o menor, e o negociado nunca abaixo do mínimo." /> : null}
      {linhas.some((l) => l.tipo === 'tributo' && !l.validadoEm) ? <Legenda>🧾 As margens usam tributos ainda não validados pelo contador.</Legenda> : null}
      <ul className="flex flex-col divide-y divide-secondary rounded-xl ring-1 ring-secondary">
        {CENARIOS.map(({ tipo, nome, para }) => {
          const c = cenarios.find((x) => x.tipo === tipo)
          return (
            <li key={tipo} className="flex min-w-0 flex-col gap-3 p-4">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div className="min-w-0 flex-1 basis-56">
                  <h3 className="text-md font-semibold text-primary">{nome}</h3>
                  <Legenda>{para}</Legenda>
                </div>
                {podeEditar && editando !== tipo ? <Botao variante="secundario" disabled={!pronto && !c} onClick={() => setEditando(tipo)} aria-label={`${c ? 'Mudar' : 'Informar'} ${nome.toLowerCase()}`}>{c ? 'Mudar' : 'Informar preço'}</Botao> : null}
              </div>
              {c ? <Numeros c={c} p={p} /> : <Legenda>{pronto ? 'Ainda não informado.' : 'Calcule o preço primeiro.'}</Legenda>}
              {c && (tipo === 'minimo_autorizado' || tipo === 'pos_negociacao') ? <Aprovar key={c.id} empresaId={empresaId} c={c} podeAprovar={podeAprovar} aoMudar={aoMudar} /> : null}
              {editando === tipo ? (
                <Formulario empresaId={empresaId} p={p} tipo={tipo} nome={nome} c={c} valorFinalResultado={tipo === 'pos_negociacao' ? valorFinalResultado : null} aoFechar={() => setEditando(null)} aoMudar={aoMudar} />
              ) : null}
            </li>
          )
        })}
      </ul>
    </section>
  )
}

function Numeros({ c, p }: { c: Cenario; p: Precificacao }) {
  if (c.erroCalculo) return <Aviso texto={c.erroCalculo} />
  if (c.calculadoEm === null || c.precoUnit === null) return <p role="status" className="text-sm text-tertiary">{reais(c.precoInformado, p.casas)} por unidade. Calculando…</p>
  const dado = (rotulo: string, valor: string) => <div className="min-w-0"><dt className="text-xs text-tertiary">{rotulo}</dt><dd className="text-sm font-medium text-primary tabular-nums">{valor}</dd></div>
  return (
    <>
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {dado('Por unidade', reais(c.precoUnit, p.casas))}
        {dado('Total', reais(c.total, 2))}
        {dado('Margem após percentuais', pct(c.margemLiquida))}
        {dado('Diferença para o estimado', pct(c.diferencaEstimado))}
      </dl>
      <div className="flex flex-wrap gap-2 empty:hidden">
        {c.abaixoDoAutorizado ? <Etiqueta cor="erro">Abaixo do mínimo autorizado</Etiqueta> : null}
        {c.abaixoDoMinimo ? <Etiqueta cor="aviso">Abaixo do preço mínimo (margem mínima)</Etiqueta> : null}
        {c.riscoInexequivel === 'RISCO' ? <Etiqueta cor="aviso">⚖️ Risco de inexequibilidade</Etiqueta> : null}
        {c.origem === 'resultado' ? <Etiqueta>Valor do resultado da disputa</Etiqueta> : c.origem === 'preco_aprovado' && p.aprovadoEm && c.precoUnit === p.precoFinalUnit ? <Etiqueta>Preço aprovado</Etiqueta> : null}
      </div>
      <Empate c={c} p={p} />
      {c.observacao ? <Legenda><bdi>{c.observacao}</bdi></Legenda> : null}
    </>
  )
}

// ⚖️ Só a conta: quem tem direito, em que ordem e em que prazo é decisão do órgão e do jurídico.
function Empate({ c, p }: { c: Cenario; p: Precificacao }) {
  if (c.melhorOferta === null) return null
  const oferta = `Melhor oferta informada: ${reais(c.melhorOferta, p.baseDisputa === 'total' ? 2 : p.casas)} ${p.baseDisputa === 'total' ? 'no total' : 'por unidade'}.`
  const empate: Record<string, string> = {
    nao_me_epp: '', sem_melhor_oferta: '', nao_parametrizado: 'Empate ficto: informe o percentual em Parâmetros para calcular.',
    com_direito: 'Com este preço há empate ficto: ME/EPP pode fazer nova oferta.', sem_direito: 'Com este preço não há empate ficto.',
  }
  return (
    <Legenda>
      {oferta} {c.cobreMelhorOferta ? 'Este preço é menor que ela.' : 'Este preço não é menor que ela.'} {c.cobreMelhorOferta ? '' : empate[c.empateFicto ?? '']}
      {c.empateLimite ? ` O empate vai até ${reais(c.empateLimite, p.casas)} por unidade (${pct(p.percentualEmpate)}, ⚖️ não validado pelo jurídico).` : ''}
    </Legenda>
  )
}

function Formulario({ empresaId, p, tipo, nome, c, valorFinalResultado, aoFechar, aoMudar }: {
  empresaId: string; p: Precificacao; tipo: TipoCenario; nome: string; c: Cenario | undefined; valorFinalResultado: string | null; aoFechar: () => void; aoMudar: () => void
}) {
  const [f, setF] = useState({ preco: paraCampo(c?.precoInformado ?? null), melhor: paraCampo(c?.melhorOferta ?? null), obs: c?.observacao ?? '' })
  const { enviando, erro, enviar } = useEnvio()
  const comum = { tipo, melhorOferta: tipo !== 'inicial' && f.melhor ? paraDecimal(f.melhor) : null, observacao: f.obs.trim() || null }
  const salvar = (corpo: object) => void enviar(async () => { await chamar('POST', `/empresas/${empresaId}/precificacoes/${p.id}/cenarios`, corpo); aoFechar(); aoMudar() })
  const melhorOk = f.melhor === '' || ehDecimal(f.melhor, 6)
  return (
    <div className="flex flex-col gap-3 rounded-xl bg-secondary p-4">
      <Aviso texto={erro} />
      {c?.aprovadoEm ? <Legenda>Salvar derruba a aprovação atual.</Legenda> : null}
      {valorFinalResultado !== null ? (
        <div className="flex flex-wrap items-center gap-3">
          <Botao variante="secundario" carregando={enviando} disabled={!melhorOk} onClick={() => salvar({ ...comum, origem: 'resultado' })}>Usar o valor final registrado</Botao>
          <Legenda>{reais(valorFinalResultado, p.baseDisputa === 'total' ? 2 : p.casas)} {p.baseDisputa === 'total' ? 'no total' : 'por unidade'}, do resultado da disputa.</Legenda>
        </div>
      ) : null}
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
        <Campo rotulo={`${nome} por unidade (R$)`} inputMode="decimal" autoComplete="off" value={f.preco} onChange={(v) => setF({ ...f, preco: v })} dica="Use vírgula nos centavos: 1.500,00." erro={f.preco !== '' && !ehDecimal(f.preco, 6)} />
        {tipo !== 'inicial' ? <Campo rotulo={`Melhor oferta conhecida, ${p.baseDisputa === 'total' ? 'total' : 'por unidade'} (opcional)`} inputMode="decimal" autoComplete="off" value={f.melhor} onChange={(v) => setF({ ...f, melhor: v })} dica="Para saber se o preço cobre a oferta e se há empate ficto." erro={!melhorOk} /> : null}
      </div>
      <Campo rotulo="Observação (opcional)" autoComplete="off" value={f.obs} onChange={(v) => setF({ ...f, obs: v })} maxLength={500} />
      <div className="flex flex-wrap gap-3">
        <Botao carregando={enviando} disabled={!ehDecimal(f.preco, 6) || !melhorOk} onClick={() => salvar({ ...comum, precoUnit: paraDecimal(f.preco) })}>Salvar</Botao>
        <Botao variante="secundario" disabled={enviando} onClick={aoFechar}>Cancelar</Botao>
        {c ? <Botao variante="texto" disabled={enviando} onClick={() => void enviar(async () => { await chamar('DELETE', `/empresas/${empresaId}/cenarios-preco/${c.id}`); aoFechar(); aoMudar() })}>Remover cenário</Botao> : null}
      </div>
    </div>
  )
}

// O piso da disputa e o preço negociado: abaixo da margem mínima ou do piso já aprovado, pede justificativa e reautenticação.
function Aprovar({ empresaId, c, podeAprovar, aoMudar }: { empresaId: string; c: Cenario; podeAprovar: boolean; aoMudar: () => void }) {
  const [just, setJust] = useState('')
  const { enviando, erro, enviar } = useEnvio()
  const alvo = c.tipo === 'pos_negociacao' ? 'preço negociado' : 'mínimo autorizado'
  const abaixo = c.abaixoDoMinimo === true || c.abaixoDoAutorizado === true
  const reaut = useReautenticacao('preco_abaixo_minimo', 'Aprovar um preço abaixo do mínimo é uma operação crítica. Confirme com o código do autenticador.', [`Aprovar ${alvo} abaixo do mínimo`])
  const calculado = c.calculadoEm !== null && c.erroCalculo === null
  if (c.aprovadoEm) {
    return (
      <div className="flex flex-col gap-1">
        <div><Etiqueta cor="sucesso">Aprovado por {c.aprovadoPor ?? '—'} em {dataHoraSP(c.aprovadoEm)}</Etiqueta></div>
        {c.justificativaAbaixo ? <Legenda>Justificativa: <bdi>{c.justificativaAbaixo}</bdi></Legenda> : null}
      </div>
    )
  }
  return (
    <div className="flex flex-col gap-3">
      <div><Etiqueta cor={c.aprovacaoDerrubada ? 'erro' : 'aviso'}>{c.aprovacaoDerrubada ? 'Aprovação derrubada: custo, parâmetro ou mínimo autorizado mudou' : 'Aguardando aprovação'}</Etiqueta></div>
      <Aviso texto={erro} />
      {podeAprovar && calculado ? (
        <>
          {abaixo ? <AreaTexto rotulo={`Justificativa (obrigatória: abaixo ${c.abaixoDoMinimo ? 'da margem mínima' : 'do mínimo autorizado'})`} value={just} onChange={setJust} maxLength={1000} /> : null}
          <div><Botao carregando={enviando} disabled={abaixo && just.trim().length < 10} onClick={() => void enviar(() => reaut.executar(async (stepUp) => { await chamar('POST', `/empresas/${empresaId}/cenarios-preco/${c.id}/aprovar`, { precoUnit: c.precoUnit, justificativa: just.trim() || null, stepUp }); aoMudar() }))}>Aprovar {alvo}</Botao>{reaut.modal}</div>
        </>
      ) : null}
    </div>
  )
}
