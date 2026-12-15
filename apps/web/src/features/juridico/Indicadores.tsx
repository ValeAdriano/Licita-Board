import { useState } from 'react'
import { Aviso, Botao, Cartao, Legenda, Selecao, Table } from '../../ui'
import { useAcesso } from '../acesso/contexto'
import { useGet } from '../acesso/useGet'
import { TIPO_PECA } from './tipos'

interface Ind {
  ano: number | null; sugeridas: number; elaboradas: number; protocoladas: number; respondidas: number; deferidas: number; indeferidas: number; revertidasPorRecurso: number; prazosCumpridos: number; prazosPerdidos: number
  porTipo: { tipo: string; elaboradas: number; protocoladas: number; respondidas: number; deferidas: number; parciais: number; indeferidas: number; taxa: string | null }[]
  porTese: { id: string; titulo: string; tipo: string; usos: number; respondidas: number; deferidas: number; indeferidas: number; taxa: string | null }[]
}
const pct = (t: string | null) => (t === null ? '—' : `${t.replace('.', ',')}%`)

// Indicadores do jurídico (10.9): contagens diretas dos registros da empresa; nada é estimado.
export function Indicadores({ empresaId }: { empresaId: string }) {
  const [ano, setAno] = useState('')
  const d = useGet<Ind>(`/empresas/${empresaId}/juridico/indicadores${ano ? `?ano=${ano}` : ''}`)
  const [anos] = useState(() => Array.from({ length: 6 }, (_, i) => String(new Date().getFullYear() - i)))
  const { pode } = useAcesso()
  const i = d.dados
  return (
    <div className="flex flex-col gap-4">
      <Aviso texto={d.erro} />
      <div className="nao-imprimir flex flex-wrap items-end gap-3">
        <div className="w-44 max-w-full"><Selecao rotulo="Período" value={ano} onChange={setAno} vazio="Todos os anos" opcoes={anos.map((a) => ({ valor: a, rotulo: a }))} /></div>
        {pode('juridico', 'exportar') ? <Botao variante="secundario" onClick={() => window.location.assign(`/api/empresas/${empresaId}/juridico/indicadores.xlsx${ano ? `?ano=${ano}` : ''}`)}>Exportar (Excel)</Botao> : null}
        <Botao variante="texto" onClick={() => window.print()}>Salvar em PDF (imprimir)</Botao>
      </div>
      {d.carregando && !i ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {i ? <>
        <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
          {([['Peças sugeridas', i.sugeridas], ['Peças elaboradas', i.elaboradas], ['Peças protocoladas', i.protocoladas], ['Respondidas', i.respondidas], ['Deferidas (total ou parcial)', i.deferidas], ['Indeferidas', i.indeferidas], ['Prazos cumpridos', i.prazosCumpridos], ['Prazos perdidos', i.prazosPerdidos]] as [string, number][]).map(([r, v]) => (
            <Cartao key={r}><Legenda>{r}</Legenda><strong className="text-display-xs">{v}</strong></Cartao>
          ))}
          <Cartao><Legenda>Licitações revertidas por recurso</Legenda><strong className="text-display-xs">{i.revertidasPorRecurso}</strong></Cartao>
        </div>
        <Cartao><h2>Por tipo de peça</h2>
          <Legenda>Taxa de deferimento = (deferido + parcialmente deferido) ÷ peças respondidas.</Legenda>
          <div className="min-w-0 overflow-x-auto rounded-xl shadow-xs ring-1 ring-secondary"><Table aria-label="Por tipo de peça" size="sm"><Table.Header><Table.Head id="tipo" isRowHeader label="Tipo" /><Table.Head id="el" label="Elaboradas" /><Table.Head id="pr" label="Protocoladas" /><Table.Head id="re" label="Respondidas" /><Table.Head id="de" label="Deferidas" /><Table.Head id="pa" label="Parciais" /><Table.Head id="in" label="Indeferidas" /><Table.Head id="tx" label="Taxa" /></Table.Header><Table.Body items={i.porTipo.map((t) => ({ ...t, id: t.tipo }))}>{(t) => <Table.Row id={t.id}><Table.Cell>{TIPO_PECA[t.tipo] ?? t.tipo}</Table.Cell><Table.Cell>{t.elaboradas}</Table.Cell><Table.Cell>{t.protocoladas}</Table.Cell><Table.Cell>{t.respondidas}</Table.Cell><Table.Cell>{t.deferidas}</Table.Cell><Table.Cell>{t.parciais}</Table.Cell><Table.Cell>{t.indeferidas}</Table.Cell><Table.Cell>{pct(t.taxa)}</Table.Cell></Table.Row>}</Table.Body></Table></div>
        </Cartao>
        <Cartao><h2>Por tese</h2>
          {i.porTese.length === 0 ? <Legenda>Nenhuma tese usada em peça ainda.</Legenda> : <div className="min-w-0 overflow-x-auto rounded-xl shadow-xs ring-1 ring-secondary"><Table aria-label="Por tese" size="sm"><Table.Header><Table.Head id="tese" isRowHeader label="Tese" /><Table.Head id="tipo" label="Tipo" /><Table.Head id="usos" label="Usos" /><Table.Head id="re" label="Respondidas" /><Table.Head id="de" label="Deferidas" /><Table.Head id="in" label="Indeferidas" /><Table.Head id="tx" label="Taxa" /></Table.Header><Table.Body items={i.porTese}>{(t) => <Table.Row id={t.id}><Table.Cell><bdi>{t.titulo}</bdi></Table.Cell><Table.Cell>{TIPO_PECA[t.tipo] ?? t.tipo}</Table.Cell><Table.Cell>{t.usos}</Table.Cell><Table.Cell>{t.respondidas}</Table.Cell><Table.Cell>{t.deferidas}</Table.Cell><Table.Cell>{t.indeferidas}</Table.Cell><Table.Cell>{pct(t.taxa)}</Table.Cell></Table.Row>}</Table.Body></Table></div>}
        </Cartao>
      </> : null}
    </div>
  )
}
