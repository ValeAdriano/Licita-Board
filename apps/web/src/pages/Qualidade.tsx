import { useState } from 'react'
import { useSearchParams } from 'react-router'
import { useAcesso, type Vinculo } from '../features/acesso/contexto'
import { useGet } from '../features/acesso/useGet'
import { ListaAchados, ResolverModal, type Achado } from '../features/qualidade/achados'
import { useTarefas } from '../features/tarefas/TarefasContexto'
import { Abas, Aviso, CabecalhoPagina, Pagina } from '../ui'

// Qualidade dos dados (Fase 13.6): problemas que a auditoria diária encontrou na empresa, com link ao item.
export default function Qualidade() {
  const { empresa } = useAcesso()
  if (!empresa) return <p className="px-4 py-10 text-center text-sm text-tertiary">Selecione uma empresa.</p>
  return <QualidadeDaEmpresa key={empresa.empresaId} empresa={empresa} />
}

function QualidadeDaEmpresa({ empresa }: { empresa: Vinculo }) {
  const { pode } = useAcesso()
  const tarefas = useTarefas()
  const [params, setParams] = useSearchParams()
  const aba = params.get('aba') === 'resolvidos' ? 'resolvidos' : 'abertos'
  const podeVer = pode('relatorios', 'visualizar')
  const base = `/empresas/${empresa.empresaId}/qualidade/achados`
  const achados = useGet<Achado[]>(podeVer ? `${base}?abertos=${aba === 'abertos' ? 1 : 0}` : null)
  const [alvo, setAlvo] = useState<Achado | null>(null)

  if (!podeVer) return <p className="px-4 py-10 text-center text-sm text-tertiary">Você não tem permissão para ver a qualidade dos dados de {empresa.empresa}.</p>
  return (
    <Pagina larga>
      <CabecalhoPagina titulo="Qualidade dos dados" subtitulo={`${empresa.empresa} · conferência diária automática`} />
      <Abas rotulo="Situação" ativa={aba} aoMudar={(id) => setParams(id === 'abertos' ? {} : { aba: id }, { replace: true })} abas={[{ id: 'abertos', rotulo: 'Abertos' }, { id: 'resolvidos', rotulo: 'Resolvidos' }]} />
      <Aviso texto={achados.erro} />
      {achados.carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {achados.dados && achados.dados.length === 0 ? <p className="px-4 py-10 text-center text-sm text-tertiary">{aba === 'abertos' ? 'Nenhum problema encontrado.' : 'Nenhum achado resolvido ainda.'}</p> : null}
      {achados.dados?.length ? <ListaAchados achados={achados.dados} podeResolver={pode('relatorios', 'editar')} aoResolver={setAlvo} /> : null}
      <ResolverModal
        achado={alvo}
        caminho={base}
        aoFechar={() => setAlvo(null)}
        aoResolvido={() => {
          setAlvo(null)
          achados.recarregar()
          tarefas.recarregar()
        }}
      />
    </Pagina>
  )
}
