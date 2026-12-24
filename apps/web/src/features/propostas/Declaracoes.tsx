import { useState } from 'react'
import { chamar } from '../../api/cliente'
import { AreaTexto, Aviso, Botao, Campo, Etiqueta, Legenda, Selecao, Vazio } from '../../ui'
import { useEnvio } from '../acesso/conta/useEnvio'
import { useGet } from '../acesso/useGet'
import { useReautenticacao } from '../acesso/useReautenticacao'
import { dataHoraSP } from '../agenda/comum'

interface Declaracao {
  id: string; titulo: string; texto: string; origem: string | null; representanteId: string | null; local: string | null; status: 'rascunho' | 'aprovada' | 'final'
  textoPronto: string; pendencias: string[]; versao: string | null; aprovadaPor: string | null; aprovadaEm: string | null; arquivoSha256: string | null; geradaEm: string | null; temPdf: boolean
}
type Representantes = { id: string; nome: string }[]
interface Permissoes { podeCadastrar: boolean; podeEditar: boolean; podeAprovar: boolean }

const STATUS = { rascunho: ['Rascunho', 'cinza'], aprovada: ['Aprovada (gerando documento)', 'marca'], final: ['Final (bloqueada)', 'sucesso'] } as const
const CAMPOS = ['empresa', 'cnpj', 'representante', 'cargo', 'orgao', 'edital', 'processo', 'modalidade', 'objeto', 'local', 'data'].map((c) => `{{${c}}}`).join(' ')

// Declarações exigidas pelo edital (Fase 08 §8). A pessoa cola o texto oficial do anexo: o sistema só preenche os dados e gera um documento por
// declaração. Não há texto jurídico padrão e nada é enviado ao portal.
export function Declaracoes({ empresaId, acompanhamentoId, representantes, ...pode }: { empresaId: string; acompanhamentoId: string; representantes: Representantes } & Permissoes) {
  const caminho = `/empresas/${empresaId}/acompanhamentos/${acompanhamentoId}/declaracoes`
  const { dados, erro, recarregar } = useGet<Declaracao[]>(caminho)
  const [criando, setCriando] = useState<{ titulo: string; origem: string } | null>(null)
  return (
    <section className="flex flex-col gap-4" aria-labelledby="h-declaracoes">
      <div className="flex flex-wrap items-center gap-3">
        <h2 id="h-declaracoes" className="min-w-0 flex-1">Declarações</h2>
        {pode.podeCadastrar && !criando ? <Botao variante="secundario" onClick={() => setCriando({ titulo: '', origem: '' })}>Nova declaração</Botao> : null}
      </div>
      <Legenda>Uma declaração para cada anexo do edital. Cole o texto oficial do anexo e marque onde entram os dados.</Legenda>
      <Trechos caminho={`${caminho}/trechos`} usar={pode.podeCadastrar ? setCriando : null} ocupado={criando !== null} />
      {criando ? (
        <div className="rounded-xl bg-primary p-4 shadow-xs ring-1 ring-secondary md:p-6">
          <Formulario inicial={criando} representantes={representantes} aoCancelar={() => setCriando(null)} salvar={async (corpo) => { await chamar('POST', caminho, corpo); setCriando(null); recarregar() }} />
        </div>
      ) : null}
      <Aviso texto={erro} />
      {!dados && !erro ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {dados?.length === 0 && !criando ? <Vazio>Nenhuma declaração criada ainda.</Vazio> : null}
      {dados?.map((d) => <Cartao key={d.id} empresaId={empresaId} d={d} representantes={representantes} aoMudar={recarregar} {...pode} />)}
    </section>
  )
}

interface Trecho { arquivo: string | null; pagina: number; texto: string }
// Onde o edital fala em declaração, literal. O sistema só localiza a palavra: decidir o que é exigido, e copiar o texto oficial, é da pessoa.
function Trechos({ caminho, usar, ocupado }: { caminho: string; usar: ((d: { titulo: string; origem: string }) => void) | null; ocupado: boolean }) {
  const { dados, erro } = useGet<{ lido: boolean; trechos: Trecho[] }>(caminho)
  if (erro) return <Aviso texto={erro} />
  if (!dados) return null
  if (!dados.lido) return <Legenda>O texto do edital ainda não foi lido pelo sistema: procure as declarações exigidas no arquivo do edital.</Legenda>
  if (dados.trechos.length === 0) return <Legenda>O sistema não achou a palavra “declaração” no texto lido do edital. Confira no arquivo.</Legenda>
  return (
    <details className="rounded-xl bg-primary p-4 shadow-xs ring-1 ring-secondary md:p-6">
      <summary className="cursor-pointer text-sm font-semibold text-brand-secondary">Onde o edital fala em declaração ({dados.trechos.length === 200 ? 'primeiros 200 trechos' : dados.trechos.length === 1 ? '1 trecho' : `${dados.trechos.length} trechos`})</summary>
      <div className="mt-3 flex flex-col gap-3">
        <Legenda>Trechos copiados do edital, achados pela palavra. O sistema não sabe quais são exigidas nem se há outras com outro nome: confira no edital.</Legenda>
        <ul className="flex flex-col divide-y divide-secondary">
          {dados.trechos.map((t, i) => (
            <li key={i} className="flex flex-wrap items-start gap-3 py-3">
              <div className="flex min-w-0 flex-1 basis-60 flex-col gap-1"><p className="text-sm text-primary [overflow-wrap:anywhere]"><bdi>{t.texto}</bdi></p><Legenda><span className="[overflow-wrap:anywhere]"><bdi>{t.arquivo ?? 'Arquivo do edital'}</bdi> · página {t.pagina}</span></Legenda></div>
              {usar ? <Botao variante="texto" aria-label={`Criar declaração: ${t.texto}`} disabled={ocupado} onClick={() => usar({ titulo: t.texto.slice(0, 200), origem: `${(t.arquivo ?? 'Edital').slice(0, 180)}, p. ${t.pagina}` })}>Criar declaração</Botao> : null}
            </li>
          ))}
        </ul>
      </div>
    </details>
  )
}

function Formulario({ inicial, representantes, salvar, aoCancelar }: { inicial?: Partial<Declaracao>; representantes: Representantes; salvar: (corpo: object) => Promise<void>; aoCancelar: () => void }) {
  const { enviando, erro, enviar } = useEnvio()
  const [f, setF] = useState({ titulo: inicial?.titulo ?? '', origem: inicial?.origem ?? '', rep: inicial?.representanteId ?? '', local: inicial?.local ?? '', texto: inicial?.texto ?? '' })
  return (
    <form
      className="flex flex-col gap-3"
      onSubmit={(e) => {
        e.preventDefault()
        void enviar(() => salvar({ titulo: f.titulo.trim(), texto: f.texto.trim(), origem: f.origem.trim() || null, representanteId: f.rep || null, local: f.local.trim() || null }))
      }}
    >
      <Aviso texto={erro} />
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
        <Campo rotulo="Título" autoFocus value={f.titulo} onChange={(v) => setF({ ...f, titulo: v })} minLength={3} maxLength={200} required />
        <Campo rotulo="Onde está no edital (anexo e página)" value={f.origem} onChange={(v) => setF({ ...f, origem: v })} maxLength={200} />
        <Selecao rotulo="Quem assina" value={f.rep} onChange={(v) => setF({ ...f, rep: v })} vazio="Escolha" opcoes={representantes.map((r) => ({ valor: r.id, rotulo: r.nome }))} />
        <Campo rotulo="Local da assinatura" value={f.local} onChange={(v) => setF({ ...f, local: v })} maxLength={120} />
      </div>
      <AreaTexto rotulo="Texto oficial do anexo" value={f.texto} onChange={(v) => setF({ ...f, texto: v })} rows={10} maxLength={20000} dica={`O sistema troca estes campos pelos dados do cadastro: ${CAMPOS}. Sem {{data}} no texto, o local e a data entram no fim; sem uma linha só de sublinhado para assinar, o bloco de assinatura também.`} />
      <div className="flex flex-wrap gap-3">
        <Botao type="submit" carregando={enviando} disabled={f.titulo.trim().length < 3 || f.texto.trim().length < 10}>Salvar declaração</Botao>
        <Botao variante="texto" onClick={aoCancelar}>Cancelar</Botao>
      </div>
    </form>
  )
}

function Cartao({ empresaId, d, representantes, podeCadastrar, podeEditar, podeAprovar, aoMudar }: { empresaId: string; d: Declaracao; representantes: Representantes; aoMudar: () => void } & Permissoes) {
  const { enviando, erro, enviar } = useEnvio()
  const [editando, setEditando] = useState(false)
  const [excluindo, setExcluindo] = useState(false)
  const reaut = useReautenticacao('proposta_final', 'Aprovar a declaração congela o texto e gera o documento final com hash. Confirme com o código do autenticador.', [`Aprovar “${d.titulo}”`])
  const base = `/empresas/${empresaId}/declaracoes/${d.id}`
  const [rotulo, cor] = STATUS[d.status]
  const rascunho = d.status === 'rascunho'
  const acao = (metodo: 'POST' | 'DELETE', caminho: string) => void enviar(async () => { await chamar(metodo, base + caminho); aoMudar() })
  const baixar = (formato: 'docx' | 'pdf') => void enviar(async () => { const r = await chamar<{ url: string }>('POST', `${base}/download`, { formato }); window.location.assign(r.url) })
  return (
    <section className="flex flex-col gap-3 rounded-xl bg-primary p-4 shadow-xs ring-1 ring-secondary md:p-6" aria-label={`Declaração ${d.titulo}`}>
      <div className="flex flex-wrap items-center gap-3">
        <h3 className="w-full min-w-0 [overflow-wrap:anywhere] sm:flex-1">{d.titulo}</h3>
        <Etiqueta cor={cor}>{rotulo}</Etiqueta>
      </div>
      {d.origem ? <Legenda>No edital: {d.origem}</Legenda> : null}
      <Aviso texto={erro} />
      {editando && rascunho ? (
        <Formulario inicial={d} representantes={representantes} aoCancelar={() => setEditando(false)} salvar={async (corpo) => { await chamar('PUT', base, corpo); setEditando(false); aoMudar() }} />
      ) : (
        <>
          {rascunho && d.pendencias.length > 0 ? (
            <div className="flex flex-col gap-1 rounded-xl border border-error bg-error-primary p-3 text-sm text-error-primary">
              <strong>Falta para aprovar ({d.pendencias.length})</strong>
              <ul className="list-disc pl-5">{d.pendencias.map((p) => <li key={p} className="[overflow-wrap:anywhere]">{p}</li>)}</ul>
            </div>
          ) : null}
          <details open={rascunho}>
            <summary className="cursor-pointer text-sm font-semibold text-brand-secondary">Ver o texto com os dados preenchidos</summary>
            <p className="mt-2 rounded-xl bg-secondary p-4 text-sm whitespace-pre-wrap text-secondary [overflow-wrap:anywhere]">{d.textoPronto}</p>
          </details>
          {d.aprovadaEm ? <Legenda>Aprovada por {d.aprovadaPor ?? '—'} em {dataHoraSP(d.aprovadaEm)}.</Legenda> : null}
          {d.arquivoSha256 ? <Legenda><span className="[overflow-wrap:anywhere]">Documento gerado em {dataHoraSP(d.geradaEm)} · SHA-256 {d.arquivoSha256}</span></Legenda> : null}
          {d.status === 'aprovada' ? <Legenda>Gerando o documento… Se não sair em alguns minutos, devolva a rascunho e aprove de novo.</Legenda> : null}
          <div className="flex flex-wrap items-center gap-3">
            {rascunho && podeAprovar ? <Botao variante="secundario" carregando={enviando} disabled={d.pendencias.length > 0} onClick={() => void enviar(() => reaut.executar(async (stepUp) => { await chamar('POST', `${base}/aprovar`, { versao: d.versao, stepUp }); aoMudar() }))}>Aprovar e gerar documento</Botao> : null}
            {d.status === 'final' ? <Botao variante="secundario" carregando={enviando} onClick={() => baixar('docx')}>Baixar Word (.docx)</Botao> : null}
            {d.status === 'final' && d.temPdf ? <Botao variante="secundario" carregando={enviando} onClick={() => baixar('pdf')}>Baixar PDF</Botao> : null}
            {rascunho && podeCadastrar ? <Botao variante="texto" onClick={() => setEditando(true)}>Editar</Botao> : null}
            {d.status === 'aprovada' ? <Botao variante="secundario" onClick={aoMudar}>Atualizar</Botao> : null}
            {d.status === 'aprovada' && podeEditar ? <Botao variante="texto" carregando={enviando} onClick={() => acao('POST', '/devolver')}>Devolver a rascunho</Botao> : null}
            {d.status === 'final' && podeCadastrar ? <Botao variante="texto" carregando={enviando} onClick={() => acao('POST', '/duplicar')}>Criar outra a partir desta</Botao> : null}
            {rascunho && podeCadastrar && !excluindo ? <Botao variante="texto" onClick={() => setExcluindo(true)}>Excluir</Botao> : null}
            {rascunho && excluindo ? <><Botao variante="perigo" carregando={enviando} onClick={() => acao('DELETE', '')}>Excluir este rascunho</Botao><Botao variante="texto" onClick={() => setExcluindo(false)}>Manter</Botao></> : null}
          </div>
        </>
      )}
      {reaut.modal}
    </section>
  )
}
