import { useEffect, useState } from 'react'
import { cx } from '@/utils/cx'
import { horaSP } from '../agenda/comum'
import { mmss, nomeItem, pedeDecisao, type Painel, type Prazo } from './tipos'

// Contagem de cada prazo de intenção sem decisão. O relógio é o do servidor: o tempo corre desde `pedidoEm` (a hora do aparelho ao pedir `d.agora`),
// então celular com a hora errada mostra o tempo certo e rede lenta nunca mostra tempo a mais. O leitor de tela ouve a situação, não cada segundo.
export function Contagem({ d, pedidoEm }: { d: Painel; pedidoEm: number }) {
  const [local, setLocal] = useState(() => Date.now())
  const correndo = d.prazos.length > 0
  useEffect(() => {
    if (!correndo) return
    const t = setInterval(() => setLocal(Date.now()), 500)
    return () => clearInterval(t)
  }, [correndo])
  if (!correndo) {
    if (!d.evento || pedeDecisao(d)) return null
    return <p role="status" className="rounded-xl bg-secondary p-4 text-sm font-medium text-secondary ring-1 ring-secondary">{d.evento.status === 'dispensado' ? 'Decisão registrada: não vamos recorrer.' : 'Intenção de recurso manifestada no portal.'}</p>
  }
  const agora = Date.parse(d.agora) + Math.max(0, local - pedidoEm)
  return (
    <section aria-label="Prazo de intenção de recurso" className="sticky top-2 z-10 flex flex-col gap-2 rounded-xl bg-primary p-2 shadow-lg ring-1 ring-secondary">
      {d.prazos.map((p) => <Relogio key={p.id} d={d} p={p} agora={agora} />)}
      <p className="px-2 text-center text-xs text-tertiary">⚖️ Regra de prazo ainda não validada pelo jurídico: vale o que o portal mostra.</p>
    </section>
  )
}

function Relogio({ d, p, agora }: { d: Painel; p: Prazo; agora: number }) {
  const falta = p.fim === null ? null : Date.parse(p.fim) - agora
  const fim = p.fim === null ? '' : horaSP(p.fim)
  const situacao = falta === null ? 'Prazo imediato: manifeste agora no portal.' : falta <= 0 ? `O prazo terminou às ${fim} sem manifestação registrada.` : `Manifeste no portal até ${fim} (Brasília).`
  return (
    <div className={cx('rounded-lg p-3 text-center', falta === null || falta <= 60_000 ? 'bg-error-solid text-white' : 'text-primary')}>
      <p className="text-sm font-medium [overflow-wrap:anywhere]">Intenção de recurso{p.participacaoId ? <> · <bdi>{nomeItem(d, p.participacaoId)?.slice(0, 60)}</bdi></> : null}</p>
      {falta !== null ? <p role="timer" aria-live="off" className={cx('font-semibold tabular-nums', d.prazos.length > 1 ? 'text-display-sm' : 'text-display-lg')}>{mmss(falta)}</p> : null}
      <p role="status" className="text-sm font-medium">{situacao}</p>
    </div>
  )
}
