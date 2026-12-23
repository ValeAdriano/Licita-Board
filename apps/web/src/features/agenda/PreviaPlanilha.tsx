import { useState } from 'react'
import { Link } from 'react-router'
import { Abas, Aviso, Botao, Etiqueta, Legenda, Vazio } from '../../ui'
import { useGet } from '../acesso/useGet'
import type { Importacao, LinhaPlanilha, ResultadoLinha } from './importacao'

const POR_PAGINA = 50
const LINK = 'rounded-xs font-semibold text-brand-secondary outline-focus-ring hover:underline focus-visible:outline-2 focus-visible:outline-offset-2'

// Linhas classificadas pelo worker, separadas pelo destino. Nenhuma linha some: a que não entra aparece com o motivo.
export function PreviaPlanilha({ empresaId, importacao: imp }: { empresaId: string; importacao: Importacao }) {
  const r = imp.resumo
  const abas = ([
    { id: 'importada', nome: 'Importadas', n: r.importadas }, { id: 'nova', nome: 'Novas', n: r.novas },
    { id: 'inconsistente', nome: 'Inconsistentes', n: r.inconsistentes }, { id: 'duplicada', nome: 'Duplicadas', n: r.duplicadas },
  ] as const).filter((a) => a.id === 'inconsistente' || a.id === 'duplicada' || a.id === (imp.status === 'confirmada' ? 'importada' : 'nova'))
  const [ativa, setAtiva] = useState<ResultadoLinha>(abas.find((a) => a.n)?.id ?? 'inconsistente')
  const [cursores, setCursores] = useState([0])
  const lista = useGet<LinhaPlanilha[]>(`/empresas/${empresaId}/agenda/importacoes/${imp.id}/linhas?resultado=${ativa}&depois=${cursores.at(-1) ?? 0}&limite=${POR_PAGINA}`)
  const linhas = lista.dados ?? []
  const celula = (l: LinhaPlanilha, campo: string) => { const i = imp.mapeamento[campo]; return i === undefined ? '' : l.dados[i] ?? '' }
  return (
    <div className="flex min-w-0 flex-col gap-4">
      <Abas rotulo="Linhas da planilha" ativa={ativa} aoMudar={(a) => { setAtiva(a); setCursores([0]) }} abas={abas.map((a) => ({ id: a.id, rotulo: `${a.nome} (${(a.n ?? 0).toLocaleString('pt-BR')})` }))} />
      <Aviso texto={lista.erro} />
      {lista.carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {lista.dados && linhas.length === 0 ? <Vazio>Nenhuma linha aqui.</Vazio> : null}
      {linhas.length > 0 ? (
        <ul className="flex flex-col divide-y divide-secondary rounded-xl bg-primary ring-1 ring-secondary">
          {linhas.map((l) => (
            <li key={l.linha} className="flex min-w-0 flex-col gap-1 p-4">
              <p className="text-sm font-medium text-primary [overflow-wrap:anywhere]">
                <span className="text-tertiary tabular-nums">Linha {l.linha}</span>{' · '}
                {[celula(l, 'numero_edital') || celula(l, 'processo') || celula(l, 'link_pncp'), celula(l, 'orgao') || celula(l, 'cnpj_orgao')].filter(Boolean).join(' · ') || 'Sem identificação'}
              </p>
              {l.motivos.map((m) => <Legenda key={m}>{m.charAt(0).toUpperCase() + m.slice(1)}.</Legenda>)}
              {l.editalId ? (
                <p className="line-clamp-2 text-sm text-secondary [overflow-wrap:anywhere]">
                  <Link className={LINK} to={l.acompanhamentoId ? `/agenda/acompanhamentos/${l.acompanhamentoId}` : `/editais/${l.editalId}`}>Edital {l.numeroEdital ?? 'sem número'}</Link>
                  {l.objeto ? ` · ${l.objeto}` : ''}
                </p>
              ) : null}
            </li>
          ))}
        </ul>
      ) : null}
      {cursores.length > 1 || linhas.length === POR_PAGINA ? (
        <div className="flex flex-wrap items-center gap-3">
          <Botao variante="secundario" disabled={cursores.length === 1} onClick={() => setCursores((c) => c.slice(0, -1))}>Anteriores</Botao>
          <Botao variante="secundario" disabled={linhas.length < POR_PAGINA} onClick={() => setCursores((c) => [...c, linhas.at(-1)?.linha ?? 0])}>Próximas</Botao>
          <Etiqueta>Página {cursores.length}</Etiqueta>
        </div>
      ) : null}
    </div>
  )
}
