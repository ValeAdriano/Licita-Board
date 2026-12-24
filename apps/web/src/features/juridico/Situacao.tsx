import { Etiqueta } from '../../ui'

const SITUACAO: Record<string, ['cinza' | 'aviso' | 'sucesso' | 'erro', string]> = {
  valido: ['sucesso', 'Válido na sessão'], vencido: ['erro', 'Vencido na sessão'], ausente: ['erro', 'Não apresentado'], depende_conferencia: ['aviso', 'Depende de conferência'],
  atende: ['sucesso', 'Atende ao edital'], nao_atende: ['erro', 'Não atende ao edital'],
}

export function Situacao({ iniciada, valor }: { iniciada: boolean; valor: string | null }) {
  const [cor, rotulo] = !iniciada ? (['cinza', 'Não conferido'] as const) : valor ? (SITUACAO[valor] ?? (['cinza', valor] as const)) : (['cinza', 'Calculando…'] as const)
  return <Etiqueta cor={cor}>{rotulo}</Etiqueta>
}
