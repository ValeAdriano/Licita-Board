import { Aviso, Table } from '../../ui'
import { useGet } from '../acesso/useGet'

interface Linha { plataforma: string; editais: number; percentual: number }
const pct = (n: number) => `${n.toLocaleString('pt-BR', { minimumFractionDigits: 1, maximumFractionDigits: 1 })}%`

export function PorPlataforma() {
  const p = useGet<Linha[]>('/plataforma/pesquisa/plataformas')
  return (
    <section className="flex flex-col gap-3" aria-labelledby="por-plataforma">
      <h2 id="por-plataforma">Editais por plataforma de disputa (últimos 30 dias)</h2>
      <p className="text-sm text-tertiary">Mostra de qual portal vêm os editais publicados no PNCP; ajuda a decidir se um portal precisa de conector próprio.</p>
      {p.erro ? <Aviso texto={p.erro} /> : !p.dados ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : p.dados.length === 0 ? (
        <p className="text-sm text-tertiary">Nenhum edital coletado nos últimos 30 dias.</p>
      ) : (
        <div className="min-w-0 overflow-x-auto rounded-xl shadow-xs ring-1 ring-secondary">
          <Table aria-label="Editais por plataforma de disputa" size="sm"><Table.Header><Table.Head id="plataforma" isRowHeader label="Plataforma" /><Table.Head id="editais" label="Editais" /><Table.Head id="pct" label="%" /></Table.Header>
            <Table.Body items={p.dados.map((l) => ({ ...l, id: l.plataforma }))}>{(l) => <Table.Row id={l.id}><Table.Cell><bdi>{l.plataforma}</bdi></Table.Cell><Table.Cell>{l.editais.toLocaleString('pt-BR')}</Table.Cell><Table.Cell>{pct(l.percentual)}</Table.Cell></Table.Row>}</Table.Body>
          </Table>
        </div>
      )}
    </section>
  )
}
