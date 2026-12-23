import { useEffect, useState } from 'react'
import { chamar } from '../../api/cliente'

interface Estado<T> {
  caminho: string | null
  dados?: T
  erro?: string
  pedidoEm?: number // hora do aparelho ao pedir
}

// Leitura simples de um GET da API. `caminho` nulo = não busca. Trocar o caminho (ou chamar
// `recarregar`) busca de novo; a resposta de um caminho antigo nunca sobrescreve a do atual.
// `recarregarEmFundo` é para releitura automática: não conta como uso (T5.17) e, se a rede ou o servidor
// falhar, mantém os dados anteriores junto do erro (quem chama decide se ainda valem). Acesso negado descarta.
export function useGet<T>(caminho: string | null) {
  const [estado, setEstado] = useState<Estado<T>>({ caminho: null })
  const [rodada, setRodada] = useState({ n: 0, fundo: false })

  useEffect(() => {
    if (!caminho) return
    let vivo = true
    const { fundo } = rodada
    const pedidoEm = Date.now()
    chamar<T>('GET', caminho, ...(fundo ? [undefined, { fundo }] as const : []))
      .then((dados) => vivo && setEstado({ caminho, dados, pedidoEm }))
      .catch((e: unknown) => {
        if (!vivo) return
        const erro = e instanceof Error ? e.message : 'Erro.'
        const manter = fundo && ![401, 403, 404].includes((e as { status?: number }).status ?? 0)
        setEstado((antes) => (manter && antes.caminho === caminho ? { ...antes, erro } : { caminho, erro }))
      })
    return () => {
      vivo = false
    }
  }, [caminho, rodada])

  const atual: Estado<T> = estado.caminho === caminho ? estado : { caminho }
  return {
    dados: atual.dados,
    erro: atual.erro ?? null,
    pedidoEm: atual.pedidoEm ?? 0,
    carregando: caminho !== null && estado.caminho !== caminho,
    recarregar: () => setRodada((r) => ({ n: r.n + 1, fundo: false })),
    recarregarEmFundo: () => setRodada((r) => ({ n: r.n + 1, fundo: true })),
  }
}
