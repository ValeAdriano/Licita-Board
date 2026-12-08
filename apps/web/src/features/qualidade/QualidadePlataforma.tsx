import { useState } from 'react'
import { Aviso, Table } from '../../ui'
import { useGet } from '../acesso/useGet'
import { dataHoraSP } from '../agenda/comum'
import { ListaAchados, ResolverModal, rotuloCodigo, type Achado } from './achados'

interface Resposta {
  porCodigo: { codigo: string; total: number; altas: number }[]
  achados: Achado[]
  rodadas: { id: string; iniciadaEm: string; concluidaEm: string | null; erro: string | null; achados: number; expurgados: number }[]
}

// Aba "Qualidade" da Plataforma (SUPERADMIN): achados que não são de uma empresa e as últimas rodadas da auditoria.
export function QualidadePlataforma() {
  const r = useGet<Resposta>('/plataforma/qualidade')
  const [alvo, setAlvo] = useState<Achado | null>(null)
  const d = r.dados
  const codigos = (d?.porCodigo ?? []).filter((c) => c.total > 0)
  return (
    <div className="flex flex-col gap-6">
      <Aviso texto={r.erro} />
      {r.carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {d ? (
        <>
          <section aria-label="Achados por tipo" className="flex flex-col gap-2">
            <h2>Achados abertos por tipo</h2>
            {codigos.length === 0 ? <p className="px-4 py-6 text-center text-sm text-tertiary">Nenhum problema encontrado.</p> : (
              <ul className="flex flex-col divide-y divide-secondary overflow-hidden rounded-xl bg-primary shadow-xs ring-1 ring-secondary">
                {codigos.map((c) => (
                  <li key={c.codigo} className="flex flex-wrap justify-between gap-2 px-4 py-3 text-sm [overflow-wrap:anywhere]">
                    <span className="text-primary">{rotuloCodigo(c.codigo)}</span>
                    <span className="text-tertiary">{c.total} no total{c.altas > 0 ? ` · ${c.altas} de gravidade alta` : ''}</span>
                  </li>
                ))}
              </ul>
            )}
          </section>
          {d.achados.length ? (
            <section aria-label="Achados da plataforma" className="flex flex-col gap-2">
              <h2>Achados da plataforma</h2>
              <ListaAchados achados={d.achados} plataforma podeResolver aoResolver={setAlvo} />
            </section>
          ) : null}
          <section aria-label="Últimas rodadas" className="flex flex-col gap-2">
            <h2>Últimas rodadas</h2>
            {d.rodadas.length === 0 ? <p className="px-4 py-6 text-center text-sm text-tertiary">Nenhuma rodada ainda.</p> : (
              <div className="overflow-x-auto rounded-xl shadow-xs ring-1 ring-secondary">
                <Table aria-label="Últimas rodadas" size="sm">
                  <Table.Header><Table.Head id="inicio" isRowHeader label="Início" /><Table.Head id="achados" label="Achados" /><Table.Head id="exp" label="Expurgados" /><Table.Head id="situacao" label="Situação" /></Table.Header>
                  <Table.Body items={d.rodadas}>{(x) => <Table.Row id={x.id}><Table.Cell>{dataHoraSP(x.iniciadaEm)}</Table.Cell><Table.Cell>{x.achados}</Table.Cell><Table.Cell>{x.expurgados}</Table.Cell><Table.Cell>{x.erro ? 'Com erro' : x.concluidaEm ? 'Concluída' : 'Em andamento'}</Table.Cell></Table.Row>}</Table.Body>
                </Table>
              </div>
            )}
          </section>
        </>
      ) : null}
      <ResolverModal achado={alvo} caminho="/plataforma/qualidade/achados" comNota={false} aoFechar={() => setAlvo(null)} aoResolvido={() => { setAlvo(null); r.recarregar() }} />
    </div>
  )
}
