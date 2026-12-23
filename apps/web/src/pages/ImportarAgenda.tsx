import { useEffect, useEffectEvent, useState } from 'react'
import { Link, useSearchParams } from 'react-router'
import { chamar } from '../api/cliente'
import { useEnvio } from '../features/acesso/conta/useEnvio'
import { useAcesso } from '../features/acesso/contexto'
import { useGet } from '../features/acesso/useGet'
import { dataHoraSP } from '../features/agenda/comum'
import { type Importacao, type ItemImportacao, plural, STATUS_IMPORTACAO } from '../features/agenda/importacao'
import { MapearPlanilha } from '../features/agenda/MapearPlanilha'
import { PreviaPlanilha } from '../features/agenda/PreviaPlanilha'
import { ArquivoTerceiro } from '../features/juridico/ArquivoTerceiro'
import { Aviso, Botao, CabecalhoPagina, Cartao, Etiqueta, Legenda, Pagina } from '../ui'

const LINK = 'rounded-xs text-sm font-semibold text-brand-secondary outline-focus-ring hover:underline focus-visible:outline-2 focus-visible:outline-offset-2'
const INTERVALO_MS = 2_500
const CONSULTAS = 48 // dois minutos

// Importar a planilha da agenda (spec 05, RF-05.13): envio, colunas, prévia e confirmação. O passo atual vem da API; `?id=` guarda a importação,
// então dá para sair e voltar. Nada entra na agenda antes de "Importar".
export default function ImportarAgenda() {
  const { empresa, pode } = useAcesso()
  const [params, setParams] = useSearchParams()
  const id = params.get('id')
  if (!empresa) return <p className="py-10 text-center text-sm text-tertiary">Selecione uma empresa.</p>
  if (!pode('agenda', 'cadastrar')) return <p className="py-10 text-center text-sm text-tertiary">Você não tem permissão para importar a agenda de {empresa.empresa}.</p>
  const abrir = (novo: string | null) => setParams(novo ? { id: novo } : {})
  return (
    <Pagina larga>
      <CabecalhoPagina titulo="Importar planilha" subtitulo={empresa.empresa} acoes={<Link className={LINK} to="/agenda">Voltar à agenda</Link>} />
      {id ? <Andamento key={id} empresaId={empresa.empresaId} id={id} aoRecomecar={() => abrir(null)} /> : <Envio key={empresa.empresaId} empresaId={empresa.empresaId} aoAbrir={abrir} />}
    </Pagina>
  )
}

function Envio({ empresaId, aoAbrir }: { empresaId: string; aoAbrir: (id: string) => void }) {
  const recentes = useGet<ItemImportacao[]>(`/empresas/${empresaId}/agenda/importacoes`)
  const enviar = async (documentoId: string) => {
    const r = await chamar<{ id: string }>('POST', `/empresas/${empresaId}/agenda/importacoes`, { documentoId })
    aoAbrir(r.id)
  }
  return (
    <>
      <Cartao>
        <h2 className="text-lg font-semibold text-primary">Enviar a planilha</h2>
        <Legenda>Cada linha é ligada a um edital que já está no sistema. O que não for encontrado aparece com o motivo, e você importa o edital em Oportunidades. O arquivo original não é alterado e nada do que já está na agenda muda.</Legenda>
        <ArquivoTerceiro empresaId={empresaId} tipos={['agenda_planilha']} descricao="Planilha da agenda" rotuloBotao="Enviar planilha" aceita={['.xlsx']} rotuloArquivo="Planilha (.xlsx, até 25 MB e 2.000 linhas)"
          legenda="Só valores são lidos: fórmulas e macros nunca são executadas. Se a planilha tem fórmulas, salve-a no Excel antes de enviar. O arquivo passa pelo antivírus e fica guardado em Documentos." aoLiberar={enviar} concluido="Planilha enviada."
          semPermissao="Para enviar o arquivo é preciso a permissão de cadastrar documentos." />
      </Cartao>
      <Aviso texto={recentes.erro} />
      {recentes.dados && recentes.dados.length > 0 ? (
        <section className="flex flex-col gap-3" aria-label="Importações recentes">
          <h2 className="text-lg font-semibold text-primary">Importações recentes</h2>
          <ul className="flex flex-col divide-y divide-secondary rounded-xl bg-primary ring-1 ring-secondary">
            {recentes.dados.map((i) => (
              <li key={i.id} className="flex flex-wrap items-center justify-between gap-3 p-4">
                <span className="flex min-w-0 flex-col gap-1">
                  <Link className={LINK} to={`/agenda/importar?id=${i.id}`}>Planilha de {dataHoraSP(i.criadaEm)}</Link>
                  {i.resumo.importadas !== undefined ? <Legenda>{plural(i.resumo.importadas, 'linha importada', 'linhas importadas')} de {i.resumo.lidas ?? 0}</Legenda> : null}
                </span>
                <Etiqueta cor={i.status === 'falhou' ? 'erro' : i.status === 'confirmada' ? 'sucesso' : 'aviso'}>{STATUS_IMPORTACAO[i.status]}</Etiqueta>
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </>
  )
}

function Andamento({ empresaId, id, aoRecomecar }: { empresaId: string; id: string; aoRecomecar: () => void }) {
  const { pode } = useAcesso()
  const base = `/empresas/${empresaId}/agenda/importacoes/${id}`
  const { dados: imp, erro, recarregar, recarregarEmFundo } = useGet<Importacao>(base)
  const [consultas, setConsultas] = useState(0)
  const [remapear, setRemapear] = useState(false)
  const envio = useEnvio()
  const trabalhando = imp?.status === 'enviada' || imp?.status === 'calculando'
  const reler = useEffectEvent(() => { setConsultas((n) => n + 1); recarregarEmFundo() })
  useEffect(() => {
    if (!trabalhando || consultas >= CONSULTAS) return
    const t = setTimeout(() => reler(), INTERVALO_MS)
    return () => clearTimeout(t)
  }, [trabalhando, consultas, imp])

  if (erro) return <><Aviso texto={erro} /><div><Botao variante="secundario" onClick={aoRecomecar}>Enviar outra planilha</Botao></div></>
  if (!imp) return <p role="status" className="text-sm text-tertiary">Carregando…</p>
  const mapear = (mapeamento: Record<string, number>) => void envio.enviar(async () => {
    await chamar('POST', `${base}/mapeamento`, { mapeamento })
    setRemapear(false); setConsultas(0); recarregar()
  })
  const novas = imp.resumo.novas ?? 0
  return (
    <>
      <Aviso texto={envio.erro} />
      {trabalhando ? (
        <Cartao>
          <p role="status" className="text-md text-secondary">{imp.status === 'enviada' ? 'Lendo a planilha…' : 'Procurando os editais e montando a prévia…'}</p>
          {consultas >= CONSULTAS ? <><Aviso tipo="atencao" texto="Está demorando mais que o normal. A importação continua: volte a esta página depois." /><div><Botao variante="secundario" onClick={() => { setConsultas(0); recarregar() }}>Verificar de novo</Botao></div></> : null}
        </Cartao>
      ) : null}
      {imp.status === 'falhou' ? <><Aviso texto={`A planilha não foi lida: ${imp.erro ?? 'motivo não informado'}.`} /><div><Botao onClick={aoRecomecar}>Enviar outra planilha</Botao></div></> : null}
      {imp.status === 'lida' || (imp.status === 'previa' && remapear) ? <MapearPlanilha importacao={imp} enviando={envio.enviando} aoConfirmar={mapear} /> : null}
      {imp.status === 'previa' && !remapear ? (
        <>
          <Cartao>
            <h2 className="text-lg font-semibold text-primary">{novas > 0 ? `${plural(novas, 'linha nova', 'linhas novas')} para importar` : 'Nenhuma linha nova para importar'}</h2>
            <Legenda>Só as linhas novas entram na agenda. A data de abertura do edital vale sobre a da planilha, e toda abertura entra a confirmar.</Legenda>
            <div className="flex flex-wrap gap-3">
              {novas > 0 ? <Botao carregando={envio.enviando} onClick={() => void envio.enviar(async () => { try { await chamar('POST', `${base}/confirmar`, { mapeamento: imp.mapeamento }) } finally { recarregar() } })}>Importar {plural(novas, 'linha', 'linhas')}</Botao> : null}
              <Botao variante="secundario" disabled={envio.enviando} onClick={() => setRemapear(true)}>Mudar colunas</Botao>
            </div>
          </Cartao>
          <PreviaPlanilha key={JSON.stringify(imp.mapeamento)} empresaId={empresaId} importacao={imp} />
        </>
      ) : null}
      {imp.status === 'confirmada' ? (
        <>
          <Aviso tipo="info" texto={`${plural(imp.resumo.importadas ?? 0, 'linha importada', 'linhas importadas')} para a agenda. Os prazos estão sendo calculados.`} />
          <PreviaPlanilha empresaId={empresaId} importacao={imp} />
        </>
      ) : null}
      {imp.status === 'previa' || imp.status === 'confirmada' ? (
        <div className="flex flex-wrap items-center gap-4">
          <Botao variante="secundario" onClick={() => window.location.assign(`/api${base}/relatorio.csv`)}>Baixar relatório</Botao>
          {(imp.resumo.inconsistentes ?? 0) > 0 && pode('editais', 'cadastrar') ? <Link className={LINK} to="/oportunidades?aba=buscar">Importar edital que falta</Link> : null}
          {imp.status === 'confirmada' ? <Link className={LINK} to="/agenda?aba=acompanhados">Ver editais acompanhados</Link> : null}
        </div>
      ) : null}
    </>
  )
}
