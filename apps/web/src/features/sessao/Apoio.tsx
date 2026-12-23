import { useState } from 'react'
import { cx } from '@/utils/cx'
import { Botao, Cartao, Etiqueta, Legenda } from '../../ui'
import { dataHoraSP } from '../agenda/comum'
import { reais, semZeros } from '../precos/formato'
import { FormularioMarco } from './Registrar'
import { MARCO, nomeItem, RECOMENDACAO, type Painel } from './tipos'

// Só o que já está registrado no parecer: durante a sessão a IA não gera nada (spec 09 §6.11, 4a).
export function Motivos({ d }: { d: Painel }) {
  if (d.motivos === null) return null
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Motivos para recorrer</h2>
      {d.motivos.length === 0 ? <Legenda>Sem análise registrada para os itens desta licitação.</Legenda> : null}
      {d.motivos.map((m) => (
        <details key={m.participacaoId} className="rounded-xl bg-secondary p-3 text-sm">
          <summary className="flex min-h-8 cursor-pointer flex-wrap items-center gap-2 font-medium text-primary">
            <Etiqueta cor={m.recomendacao === 'recorrer' ? 'marca' : 'cinza'}>{m.recomendacao ? RECOMENDACAO[m.recomendacao] : 'Sem recomendação'}</Etiqueta>
            <span className="min-w-0 flex-1 [overflow-wrap:anywhere]"><bdi>{nomeItem(d, m.participacaoId)}</bdi></span>
            <span className="text-xs text-tertiary">{m.achados.length} com prova</span>
          </summary>
          {m.justificativa ? <p className="mt-2 text-secondary [overflow-wrap:anywhere]"><bdi>{m.justificativa}</bdi></p> : null}
          <ul className="mt-2 flex list-disc flex-col gap-2 pl-5 text-secondary">
            {m.achados.map((a, n) => (
              <li key={n} className="[overflow-wrap:anywhere]"><bdi>{a.descricao}</bdi> ({a.classificacao}){a.citacao ? <span className="block text-tertiary">“<bdi>{a.citacao}</bdi>”</span> : null}{a.prova ? <span className="block text-tertiary">Prova: <bdi>{a.prova}</bdi></span> : null}</li>
            ))}
          </ul>
        </details>
      ))}
    </Cartao>
  )
}

// Sem conexão o número pode ter caído: some até a próxima leitura.
export function Pisos({ d, desatualizado }: { d: Painel; desatualizado: boolean }) {
  if (d.pisos === null) return null
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Mínimo autorizado</h2>
      {desatualizado ? <Legenda>Sem conexão: o número pode ter mudado e volta quando a tela atualizar.</Legenda> : d.pisos.length === 0 ? <Legenda>Nenhum item tem mínimo aprovado agora.</Legenda> : (
        <ul className="flex flex-col gap-3">
          {d.pisos.map((p) => (
            <li key={p.participacaoId} className="flex flex-wrap items-baseline justify-between gap-2">
              <span className="min-w-0 text-sm text-secondary [overflow-wrap:anywhere]"><bdi>{nomeItem(d, p.participacaoId)}</bdi></span>
              <span className="text-lg font-semibold text-primary tabular-nums">{p.base === 'total' ? `${reais(p.pisoTotal, 2)} no total` : `${reais(p.piso, Math.max(2, semZeros(p.piso).split('.')[1]?.length ?? 0))} por unidade`}</span>
            </li>
          ))}
        </ul>
      )}
    </Cartao>
  )
}

export function Historico({ empresaId, d, podeEditar, aoMudar }: { empresaId: string; d: Painel; podeEditar: boolean; aoMudar: () => void }) {
  const [corrigindo, setCorrigindo] = useState<string | null>(null)
  if (d.marcos.length === 0) return null
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Registro da sessão</h2>
      <ol className="flex flex-col divide-y divide-secondary">
        {d.marcos.map((m) => (
          <li key={m.id} className="flex flex-col gap-2 py-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="min-w-0">
                <p className={cx('text-sm font-medium', m.corrigido ? 'text-tertiary line-through' : 'text-primary')}>{MARCO[m.marco]}{m.duracaoMin ? ` · ${m.duracaoMin} min` : ''}{m.classificacao ? ` · ficamos em ${m.classificacao}º` : ''}</p>
                <Legenda>{dataHoraSP(m.ocorridoEm)}{m.quem ? ` · ${m.quem}` : ''}{m.arrematanteNome ? <> · <bdi>{m.arrematanteNome}</bdi></> : null}{m.corrigido ? ' · corrigido' : ''}</Legenda>
              </div>
              {podeEditar && m.marco !== 'intencao_dispensada' && !m.corrigido && m.recente && corrigindo !== m.id ? <Botao variante="texto" onClick={() => setCorrigindo(m.id)} aria-label={`Corrigir ${MARCO[m.marco]}, ${dataHoraSP(m.ocorridoEm)}`}>Corrigir</Botao> : null}
            </div>
            {corrigindo === m.id ? <FormularioMarco empresaId={empresaId} d={d} tipo={m.marco} marco={m} aoFechar={() => setCorrigindo(null)} aoSalvar={() => { setCorrigindo(null); aoMudar() }} /> : null}
          </li>
        ))}
      </ol>
    </Cartao>
  )
}
