import { useEffect, useEffectEvent, useState } from 'react'
import { Link, useParams } from 'react-router'
import { useAcesso } from '../features/acesso/contexto'
import { useGet } from '../features/acesso/useGet'
import { Calculadora, type DadosPreco } from '../features/precos/Calculadora'
import { Piso } from '../features/precos/Piso'
import { Botao, CabecalhoPagina, Etiqueta, Pagina } from '../ui'

// Formação de preços de um item (Fase 07). Custos e margens são sigilo comercial: só quem tem "Ver custos e margens" acessa.
export default function Preco() {
  const { id } = useParams()
  const { empresa, pode } = useAcesso()
  const empresaId = empresa?.empresaId ?? null
  const verCustos = pode('precos', 'ver_custos_margens')
  const det = useGet<DadosPreco>(empresaId && id && verCustos ? `/empresas/${empresaId}/participacoes/${id}/preco` : null)
  // o worker recalcula em segundos: consulta de novo algumas vezes, depois fica o botão Atualizar
  const [{ consultas, mudou }, setRelida] = useState({ consultas: 0, mudou: false })
  const dados = det.dados
  const calculando = !!dados?.precificacao && (dados.precificacao.calculadoEm === null || dados.cenarios.some((c) => c.calculadoEm === null))
  const reler = useEffectEvent(() => { setRelida((r) => ({ ...r, consultas: r.consultas + 1 })); det.recarregarEmFundo() })
  useEffect(() => {
    if (consultas >= 10 || !(calculando || (mudou && consultas < 2))) return // depois de uma mudança relê ao menos duas vezes
    const t = setTimeout(() => reler(), 2_000)
    return () => clearTimeout(t)
  }, [calculando, consultas, mudou, dados])
  if (!empresaId || !id) return <p className="py-10 text-center text-sm text-tertiary">Selecione uma empresa.</p>
  if (!verCustos && pode('precos', 'visualizar')) {
    return (
      <Pagina>
        <Link to="/agenda">← Agenda</Link>
        <CabecalhoPagina titulo="Preço do item" subtitulo="Custos e margens são sigilo comercial e não aparecem para você." />
        <Piso empresaId={empresaId} participacaoId={id} />
      </Pagina>
    )
  }
  if (det.erro || !verCustos) return <p className="py-10 text-center text-sm text-tertiary">Preço não encontrado ou sem permissão para ver custos e margens.</p>
  if (!det.dados) return <p role="status" className="text-sm text-tertiary">Carregando…</p>
  const d = det.dados
  return (
    <Pagina larga>
      <Link to="/agenda">← Agenda</Link>
      <CabecalhoPagina titulo={`Formação de preços · item ${d.item?.numeroItem ?? ''}`} subtitulo={`${d.item?.descricao ?? ''}`.slice(0, 200)} acoes={<Etiqueta cor="aviso">Custos e margens: sigilo comercial</Etiqueta>} />
      <Calculadora empresaId={empresaId} participacaoId={id} d={d} podeEditar={pode('precos', 'editar')} podeAprovar={pode('precos', 'aprovar')} aoMudar={() => { setRelida({ consultas: 0, mudou: true }); det.recarregar() }} />
      <div><Botao variante="texto" onClick={det.recarregar}>Atualizar</Botao></div>
    </Pagina>
  )
}
