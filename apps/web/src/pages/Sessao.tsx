import { useEffect, useEffectEvent } from 'react'
import { Link, useParams } from 'react-router'
import { useAcesso } from '../features/acesso/contexto'
import { useGet } from '../features/acesso/useGet'
import { dataHoraSP } from '../features/agenda/comum'
import { Historico, Motivos, Pisos } from '../features/sessao/Apoio'
import { Contagem } from '../features/sessao/Contagem'
import { Registrar } from '../features/sessao/Registrar'
import type { Painel } from '../features/sessao/tipos'
import { Aviso, Botao, CabecalhoPagina, Etiqueta, Legenda, Pagina } from '../ui'

const INTERVALO_MS = 15_000

// Modo sessão (spec 09 §6): quem está na disputa registra com um toque; o sistema avisa o jurídico na hora. Feito para o celular, com uma mão.
export default function Sessao() {
  const { id } = useParams()
  const { empresa, pode } = useAcesso()
  const empresaId = empresa?.empresaId ?? null
  const r = useGet<Painel>(empresaId && id ? `/empresas/${empresaId}/acompanhamentos/${id}/sessao` : null)
  // outra pessoa pode registrar ou decidir: relê em fundo, e na hora em que a tela volta a aparecer
  const reler = useEffectEvent(() => { if (!document.hidden) r.recarregarEmFundo() })
  useEffect(() => {
    const t = setInterval(() => reler(), INTERVALO_MS)
    const aoVoltar = () => reler()
    document.addEventListener('visibilitychange', aoVoltar)
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', aoVoltar) }
  }, [])
  if (!empresaId || !id) return <p className="py-10 text-center text-sm text-tertiary">Selecione uma empresa.</p>
  const d = r.dados
  if (!d) {
    return r.erro
      ? <Pagina><Aviso texto={r.erro} /><div><Botao variante="secundario" onClick={r.recarregar}>Tentar de novo</Botao></div></Pagina>
      : <p role="status" className="text-sm text-tertiary">Carregando…</p>
  }
  const podeEditar = pode('agenda', 'editar')
  // depois de registrar também relê em fundo: se a rede cair nessa hora, a contagem continua na tela
  return (
    <Pagina>
      <Link to={`/agenda/acompanhamentos/${id}`}>← Acompanhamento</Link>
      <CabecalhoPagina
        titulo="Modo sessão"
        subtitulo={<><bdi>{d.orgao}</bdi>{d.numeroEdital ? ` · nº ${d.numeroEdital}` : ''} · abertura {dataHoraSP(d.dataAbertura)}{d.aberturaConfirmada ? '' : ' (a confirmar)'}</>}
        acoes={<><Etiqueta cor={d.aberta ? 'sucesso' : 'cinza'}>{d.aberta ? 'Sessão aberta' : 'Sessão fechada'}</Etiqueta>{d.linkDisputa ? <a href={d.linkDisputa} target="_blank" rel="noreferrer noopener">Abrir o portal<span className="sr-only"> (abre em nova aba)</span></a> : null}</>}
      />
      {r.erro ? <Aviso tipo="atencao" texto="Sem conexão: a tela pode estar desatualizada. O que você registrar agora pode não ser enviado; confira e registre de novo." /> : null}
      <Contagem d={d} pedidoEm={r.pedidoEm} />
      <Registrar empresaId={empresaId} d={d} podeEditar={podeEditar} podeDecidir={pode('juridico', 'elaborar_peca')} aoMudar={r.recarregarEmFundo} />
      <Pisos d={d} desatualizado={r.erro !== null} />
      <Motivos d={d} />
      <Historico empresaId={empresaId} d={d} podeEditar={podeEditar} aoMudar={r.recarregarEmFundo} />
      <Legenda>O sistema não acessa o portal, não lê lances nem mensagens e não manifesta nada: ele só avisa a equipe com o que você registra aqui.</Legenda>
    </Pagina>
  )
}
