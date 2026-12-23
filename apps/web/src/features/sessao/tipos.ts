export type TipoMarco = 'sessao_aberta' | 'lances_encerrados' | 'arrematante_definido' | 'habilitacao_em_julgamento' | 'prazo_intencao_aberto' | 'intencao_manifestada' | 'intencao_dispensada' | 'sessao_suspensa' | 'sessao_encerrada'
export interface Marco {
  id: string; marco: TipoMarco; ocorridoEm: string; duracaoMin: number | null; fim: string | null; participacaoId: string | null; classificacao: number | null
  arrematanteCnpj: string | null; arrematanteNome: string | null; observacao: string | null; quem: string | null; corrigido: boolean; recente: boolean
}
export interface Prazo { id: string; participacaoId: string | null; abertoEm: string; duracaoMin: number | null; fim: string | null }
export interface Painel {
  id: string; orgao: string; numeroEdital: string | null; portal: string | null; linkDisputa: string | null; dataAbertura: string | null; aberturaConfirmada: boolean
  agora: string; aberta: boolean; marcos: Marco[]; prazos: Prazo[] // sem decisão, o que termina antes primeiro
  evento: { id: string; status: string; regraValidada: boolean } | null
  itens: { participacaoId: string; numeroItem: number; item: string }[]
  motivos: { participacaoId: string; recomendacao: string | null; justificativa: string | null; achados: { descricao: string; classificacao: string; prova: string | null; citacao: string | null }[] }[] | null
  pisos: { participacaoId: string; piso: string; pisoTotal: string; base: 'unitario' | 'total' }[] | null
}
export const MARCO: Record<TipoMarco, string> = {
  sessao_aberta: 'Sessão aberta', lances_encerrados: 'Lances encerrados', arrematante_definido: 'Arrematante definido', habilitacao_em_julgamento: 'Habilitação em julgamento',
  prazo_intencao_aberto: 'Prazo de intenção aberto', intencao_manifestada: 'Intenção manifestada no portal', intencao_dispensada: 'Não vamos recorrer', sessao_suspensa: 'Sessão suspensa', sessao_encerrada: 'Sessão encerrada',
}
export const RECOMENDACAO: Record<string, string> = { recorrer: 'Recorrer', nao_recorrer: 'Não recorrer', apenas_registrar: 'Apenas registrar' }
const DECIDIDO = ['protocolado', 'respondido', 'dispensado']
/** A intenção de recurso está lançada e ninguém decidiu (o fim do prazo não decide por ninguém). */
export const pedeDecisao = (d: Painel): boolean => d.evento !== null && !DECIDIDO.includes(d.evento.status)
export const nomeItem = (d: Painel, id: string | null): string | null => {
  const i = d.itens.find((x) => x.participacaoId === id)
  return i ? `Item ${i.numeroItem} · ${i.item}` : null
}
/** "12:05"; nunca negativo. */
export const mmss = (ms: number): string => {
  const s = Math.max(0, Math.ceil(ms / 1000))
  const h = Math.floor(s / 3600)
  const dois = (n: number) => String(n).padStart(2, '0')
  return `${h > 0 ? `${h}:` : ''}${dois(Math.floor((s % 3600) / 60))}:${dois(s % 60)}`
}
