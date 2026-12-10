import { useState } from 'react'
import { Link } from 'react-router'
import { chamar, ErroApi } from '../../api/cliente'
import { Aviso, AreaTexto, Botao, Etiqueta, Modal } from '../../ui'
import { dataHoraSP, dataSP } from '../agenda/comum'

export interface Achado {
  id: string
  codigo: string
  gravidade: 'alta' | 'media' | 'baixa'
  tabela: string
  registroId: string
  detalhe: Record<string, unknown> | null
  criadoEm: string
  resolvidoEm?: string | null
  nota?: string | null
}

export const ROTULO_CODIGO: Record<string, string> = {
  edital_nao_encontrado: 'Edital esperado não encontrado',
  edital_duplicado: 'Edital duplicado',
  fonte_com_erro: 'Fonte de editais com erro',
  produto_classificacao_suspeita: 'Produto possivelmente mal classificado',
  ficha_desatualizada: 'Ficha técnica desatualizada',
  documento_pendente: 'Documento pendente',
  alerta_nao_enviado: 'Alerta não enviado',
  prazo_divergente: 'Prazo diferente do recálculo',
  job_falhando: 'Tarefa automática falhando',
}
export const rotuloCodigo = (c: string): string => ROTULO_CODIGO[c] ?? c

const GRAVIDADE = { alta: ['erro', 'Alta'], media: ['aviso', 'Média'], baixa: ['cinza', 'Baixa'] } as const
const MOTIVO_FICHA: Record<string, string> = { vencida: 'validade vencida', situacao: 'situação diferente de vigente', emissao_antiga: 'emissão muito antiga' }

const dia = (v: unknown): string => (typeof v === 'string' ? dataSP(v.length === 10 ? `${v}T12:00:00-03:00` : v) : '—')

// Texto curto do detalhe, sem expor nada além do que a API já devolve (ids, contagens, datas, códigos).
export function resumo(a: Achado): string {
  const d = a.detalhe ?? {}
  switch (a.codigo) {
    case 'prazo_divergente':
      return `Gravado ${dia(d.gravado)}, recálculo ${dia(d.recalculado)}.`
    case 'ficha_desatualizada':
      return `Motivo: ${MOTIVO_FICHA[String(d.motivo)] ?? String(d.motivo ?? 'a conferir')}.`
    case 'documento_pendente':
      return `${Number(d.ausentes ?? 0)} ausente(s) e ${Number(d.vencidos ?? 0)} vencido(s).`
    case 'alerta_nao_enviado':
      return `Aviso ${String(d.marco ?? '')} do prazo sem registro de envio.`
    case 'job_falhando':
      return `${a.registroId}: ${Number(d.falhas_24h ?? 0)} falha(s) nas últimas 24 h.`
    case 'edital_nao_encontrado':
      return `Sem captura há ${Number(d.horas ?? 0)} h.`
    case 'edital_duplicado':
      return `${Array.isArray(d.ids) ? d.ids.length : 2} registros iguais.`
    case 'produto_classificacao_suspeita':
      return 'Categoria do produto difere da dos itens vendidos.'
    default:
      return ''
  }
}

export function linkDoAchado(a: Achado, plataforma = false): string | null {
  if (a.codigo === 'ficha_desatualizada' && !plataforma) return '/cadastros?aba=produtos'
  if ((a.codigo === 'prazo_divergente' || a.codigo === 'alerta_nao_enviado') && !plataforma) return '/agenda'
  if (a.codigo === 'documento_pendente' && !plataforma) return `/agenda/acompanhamentos/${a.registroId}?aba=documentos`
  return null
}

export function ListaAchados({ achados, plataforma = false, podeResolver, aoResolver }: { achados: Achado[]; plataforma?: boolean; podeResolver: boolean; aoResolver: (a: Achado) => void }) {
  return (
    <ul className="flex flex-col divide-y divide-secondary overflow-hidden rounded-xl bg-primary shadow-xs ring-1 ring-secondary">
      {achados.map((a) => {
        const link = linkDoAchado(a, plataforma)
        const [cor, nome] = GRAVIDADE[a.gravidade]
        return (
          <li key={a.id} className="flex flex-wrap items-start gap-3 px-4 py-3">
            <span className="flex min-w-0 flex-1 flex-col gap-0.5 [overflow-wrap:anywhere]">
              <strong className="text-primary">{rotuloCodigo(a.codigo)}</strong>
              <span className="text-sm text-tertiary">{resumo(a)}</span>
              <span className="text-sm text-tertiary">
                Encontrado em {dataHoraSP(a.criadoEm)}
                {a.resolvidoEm ? ` · resolvido em ${dataHoraSP(a.resolvidoEm)}` : ''}
              </span>
              {a.nota ? <span className="text-sm text-secondary">Nota: <bdi>{a.nota}</bdi></span> : null}
              {link ? <Link to={link} className="text-sm font-semibold text-brand-secondary">Abrir o item</Link> : null}
            </span>
            <Etiqueta cor={cor}>{nome}</Etiqueta>
            {podeResolver && !a.resolvidoEm ? <Botao variante="secundario" onClick={() => aoResolver(a)}>Marcar como resolvido</Botao> : null}
          </li>
        )
      })}
    </ul>
  )
}

// Marcar como resolvido: nota opcional (até 500). Um envio por vez; o erro fica no próprio diálogo.
export function ResolverModal({ achado, caminho, comNota = true, aoFechar, aoResolvido }: { achado: Achado | null; caminho: string; comNota?: boolean; aoFechar: () => void; aoResolvido: () => void }) {
  const [nota, setNota] = useState('')
  const [enviando, setEnviando] = useState(false)
  const [erro, setErro] = useState<string | null>(null)
  async function enviar() {
    if (!achado || enviando) return
    setEnviando(true)
    setErro(null)
    try {
      await chamar('POST', `${caminho}/${achado.id}/resolver`, comNota ? { nota: nota.trim() || null } : undefined)
      setNota('')
      aoResolvido()
    } catch (e) {
      setErro(e instanceof ErroApi ? e.message : 'Não foi possível marcar como resolvido.')
    } finally {
      setEnviando(false)
    }
  }
  return (
    <Modal aberto={achado !== null} titulo="Marcar como resolvido" aoFechar={aoFechar}>
      {achado ? <p className="text-sm text-tertiary [overflow-wrap:anywhere]">{rotuloCodigo(achado.codigo)}. O achado sai da lista de abertos e fica em Resolvidos.</p> : null}
      {comNota ? <AreaTexto rotulo="Nota (opcional)" value={nota} onChange={setNota} rows={3} maxLength={500} disabled={enviando} /> : null}
      <Aviso texto={erro} />
      <div className="flex flex-wrap justify-end gap-2">
        <Botao variante="secundario" onClick={aoFechar}>Cancelar</Botao>
        <Botao carregando={enviando} onClick={() => void enviar()}>Marcar como resolvido</Botao>
      </div>
    </Modal>
  )
}
