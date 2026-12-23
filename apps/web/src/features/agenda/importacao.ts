export type StatusImportacao = 'enviada' | 'lida' | 'calculando' | 'previa' | 'confirmada' | 'falhou'
export type ResultadoLinha = 'nova' | 'duplicada' | 'inconsistente' | 'importada'
export interface Resumo { lidas?: number; novas?: number; duplicadas?: number; inconsistentes?: number; importadas?: number }
export interface Importacao {
  id: string; status: StatusImportacao; erro: string | null; aba: string | null; abasIgnoradas: string[]; colunas: string[]
  mapeamento: Record<string, number>; resumo: Resumo; criadaEm: string; amostra: string[][]
}
export interface ItemImportacao { id: string; status: StatusImportacao; erro: string | null; resumo: Resumo; criadaEm: string }
export interface LinhaPlanilha {
  linha: number; resultado: ResultadoLinha | null; motivos: string[]; dados: string[]
  editalId: string | null; numeroEdital: string | null; objeto: string | null; acompanhamentoId: string | null
}

export const STATUS_IMPORTACAO: Record<StatusImportacao, string> = {
  enviada: 'Lendo a planilha', lida: 'Aguardando as colunas', calculando: 'Montando a prévia', previa: 'Prévia pronta', confirmada: 'Importada', falhou: 'Não foi lida',
}

// Os mesmos campos do worker (rules/planilha_agenda.py) e do banco (priv.mapear_importacao_agenda).
export const CAMPOS_EDITAL = [
  { campo: 'numero_edital', rotulo: 'Número do edital' }, { campo: 'modalidade', rotulo: 'Modalidade' }, { campo: 'orgao', rotulo: 'Órgão' }, { campo: 'cnpj_orgao', rotulo: 'CNPJ do órgão' },
  { campo: 'processo', rotulo: 'Processo' }, { campo: 'link_pncp', rotulo: 'Link do edital no PNCP' },
]
export const CAMPOS_EXTRAS = [
  { campo: 'item', rotulo: 'Número do item' }, { campo: 'abertura', rotulo: 'Data de abertura' }, { campo: 'portal', rotulo: 'Portal da disputa' },
  { campo: 'link_disputa', rotulo: 'Link da disputa' }, { campo: 'marca', rotulo: 'Marca' }, { campo: 'modelo', rotulo: 'Modelo' },
  { campo: 'valor_unitario', rotulo: 'Valor unitário' }, { campo: 'observacoes', rotulo: 'Observações' }, { campo: 'cnpj_empresa', rotulo: 'CNPJ da nossa empresa' },
]

/** O que falta no mapeamento para achar o edital de cada linha; nulo quando está completo. */
export function faltaNoMapeamento(m: Record<string, number>): string | null {
  const usadas = Object.values(m)
  if (new Set(usadas).size !== usadas.length) return 'A mesma coluna está em dois campos.'
  if ('link_pncp' in m) return null
  if (!('numero_edital' in m) && !('processo' in m)) return 'Escolha a coluna do número do edital, do processo ou do link do PNCP.'
  if (!('orgao' in m) && !('cnpj_orgao' in m)) return 'Escolha a coluna do órgão ou do CNPJ dele: o mesmo número existe em vários órgãos.'
  return null
}

export const plural = (n: number, um: string, varios: string): string => `${n.toLocaleString('pt-BR')} ${n === 1 ? um : varios}`
