import { useEffect, useEffectEvent } from 'react'
import { Aviso, Botao, Cartao, Legenda } from '../../ui'
import { useGet } from '../acesso/useGet'
import { dataHoraSP } from '../agenda/comum'
import { reais } from './formato'

interface RespostaPiso { piso: string | null; pisoTotal: string | null; base: 'unitario' | 'total' | null; aprovadoEm: string | null }

// Para quem opera a disputa sem ver custos nem margens: só o número aprovado (spec 07 §9, pergunta 2).
export function Piso({ empresaId, participacaoId }: { empresaId: string; participacaoId: string }) {
  const r = useGet<RespostaPiso>(`/empresas/${empresaId}/participacoes/${participacaoId}/piso-autorizado`)
  // durante a disputa um custo pode mudar: número velho na tela seria um piso falso
  const reler = useEffectEvent(() => { if (!document.hidden) r.recarregarEmFundo() }) // releitura automática não conta como uso (T5.17)
  useEffect(() => {
    const t = setInterval(() => reler(), 20_000)
    const aoVoltar = () => reler()
    document.addEventListener('visibilitychange', aoVoltar)
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', aoVoltar) }
  }, [])
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Mínimo autorizado</h2>
      <Aviso texto={r.erro} />
      {r.carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {r.dados && !r.erro && r.dados.piso === null ? <Aviso tipo="atencao" texto="Não há mínimo aprovado agora. Peça a aprovação antes de baixar o preço." /> : null}
      {r.dados?.piso && !r.erro ? (
        <>
          <p className="text-display-xs font-semibold text-primary tabular-nums">{reais(r.dados.piso, 6).replace(/(,\d\d)(\d*?)0+$/, '$1$2')} <span className="text-md font-normal text-tertiary">por unidade</span></p>
          <p className="text-md text-secondary tabular-nums">{reais(r.dados.pisoTotal, 2)} no total{r.dados.base === 'total' ? ' (a disputa é pelo total)' : ''}</p>
          <Legenda>Aprovado em {dataHoraSP(r.dados.aprovadoEm)}. Se um custo mudar, a aprovação cai e este número some. A tela confere a cada 20 segundos. O sistema não dá lances.</Legenda>
        </>
      ) : null}
      <div><Botao variante="secundario" onClick={r.recarregar}>Atualizar</Botao></div>
    </Cartao>
  )
}
