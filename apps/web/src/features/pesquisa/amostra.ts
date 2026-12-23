// Amostra de cobertura (spec 04, RF-04.17): editais reais conhecidos, comparados com o que o sistema coletou.
export const META = 95

export const CAUSA: Record<string, string> = {
  fonte_nao_coberta: 'Fonte ou estado fora da cobertura',
  filtro_uf_modalidade: 'Filtro de UF ou modalidade',
  falha_conector: 'Falha do conector',
  janela_de_data: 'Fora da janela de datas da busca',
  nao_publicado_no_pncp: 'Não publicado no PNCP',
  outra: 'Outra causa',
}

export interface ItemAmostra {
  id: string; referencia: string; uf: string; orgaoNome: string | null; dataPublicacao: string | null
  resultadoId: string | null; encontrado: boolean | null; apuradoEm: string | null; editalId: string | null; causa: string | null; causaDetalhe: string | null
}
export interface Amostra { meses: string[]; mes: string | null; itens: ItemAmostra[] }

// Os mesmos formatos que o worker reconhece (pesquisa/cobertura.py): número de controle ou link do edital no PNCP.
const CONTROLE = /\b\d{14}-\d-\d{6}\/\d{4}\b/
const LINK = /\/editais\/\d{14}\/\d{4}\/\d{1,9}/

/** Uma referência por linha, com o órgão depois de ponto e vírgula. Linha sem número do PNCP nunca seria encontrada: volta como inválida. */
export function lerLinhas(texto: string): { itens: { referencia: string; orgaoNome: string | null }[]; invalidas: number[] } {
  const itens: { referencia: string; orgaoNome: string | null }[] = []
  const invalidas: number[] = []
  texto.split('\n').forEach((linha, i) => {
    if (!linha.trim()) return
    const [ref = '', ...resto] = linha.split(';')
    const referencia = ref.trim()
    if (referencia.length > 300 || !(CONTROLE.test(referencia) || LINK.test(referencia))) invalidas.push(i + 1)
    else itens.push({ referencia, orgaoNome: resto.join(';').trim().slice(0, 200) || null })
  })
  return { itens, invalidas }
}

/** Percentual com uma casa, arredondado para baixo: 94,96% não vira 95%. */
export const percentual = (encontrados: number, total: number): string => (total ? Math.floor((encontrados * 1000) / total) / 10 : 0).toLocaleString('pt-BR')

export const nomeMes = (mes: string): string => new Date(`${mes}T12:00:00Z`).toLocaleDateString('pt-BR', { month: 'long', year: 'numeric', timeZone: 'UTC' })

/** O mês atual e os 11 anteriores (dia 1º), do mais novo para o mais antigo. */
export function ultimosMeses(hoje = new Date()): string[] {
  const [ano = 0, mes = 1] = hoje.toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' }).split('-').map(Number)
  return Array.from({ length: 12 }, (_, i) => new Date(Date.UTC(ano, mes - 1 - i, 1)).toISOString().slice(0, 10))
}
