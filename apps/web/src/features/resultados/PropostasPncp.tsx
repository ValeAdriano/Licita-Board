import { useState } from 'react'
import { useSearchParams } from 'react-router'
import { chamar } from '../../api/cliente'
import { useEnvio } from '../acesso/conta/useEnvio'
import { useGet } from '../acesso/useGet'
import { dataHoraSP, paraIsoSP } from '../agenda/comum'
import { Abas, AreaTexto, Aviso, Botao, Campo, Cartao, Etiqueta, Legenda, Modal, Selecao, Vazio } from '../../ui'

export interface PropostaAgenda {
  id: string
  status: 'pendente' | 'confirmada' | 'descartada'
  tipoEvento: string | null
  dataBase: string
  decididoEm: string | null
  eventoId: string | null
  documentoId: string
  tipo: string
  subtipo: string | null
  dataAto: string
  linkPublico: string | null
  confianca: 'certa' | 'provavel'
  observacao: string | null
}

const TIPOS_PRAZO: Record<string, string> = {
  resposta_administracao: 'Resposta da administração',
  intencao_recurso: 'Intenção de recurso',
  razoes_recurso: 'Razões de recurso',
  contrarrazoes: 'Contrarrazões',
  regularizacao_fiscal_me_epp: 'Regularização fiscal (ME/EPP)',
}
const OPCOES_PRAZO = Object.entries(TIPOS_PRAZO).map(([valor, rotulo]) => ({ valor, rotulo }))

const ROTULO_ATO: Record<string, string> = {
  ata_sessao: 'Ata da sessão',
  decisao: 'Decisão administrativa',
  impugnacao: 'Impugnação',
  resposta: 'Resposta da administração',
  termo_julgamento: 'Termo de julgamento',
  adjudicacao: 'Termo de adjudicação',
  homologacao: 'Termo de homologação',
  ata_registro_precos: 'Ata de registro de preços',
  contrato: 'Contrato',
  empenho: 'Nota de empenho',
  recurso_terceiro: 'Recurso de terceiro',
  contrarrazoes_terceiro: 'Contrarrazões de terceiro',
  outro: 'Outro ato',
}

const dia = (d: string) => {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(d)
  return m ? `${m[3]}/${m[2]}/${m[1]}` : d
}

type Aba = 'pendentes' | 'decididas'

// Atos publicados no PNCP que viram prazo na agenda só depois da confirmação de uma pessoa (a data NÃO é calculada aqui).
export function PropostasPncp({ empresaId, acompanhamentoId, podeEditar }: { empresaId: string; acompanhamentoId: string; podeEditar: boolean }) {
  const [busca, setBusca] = useSearchParams()
  const aba: Aba = busca.get('atos') === 'decididas' ? 'decididas' : 'pendentes'
  const base = `/empresas/${empresaId}/acompanhamentos/${acompanhamentoId}/propostas-agenda`
  const pend = useGet<PropostaAgenda[]>(aba === 'pendentes' ? `${base}?status=pendente` : null)
  const conf = useGet<PropostaAgenda[]>(aba === 'decididas' ? `${base}?status=confirmada` : null)
  const desc = useGet<PropostaAgenda[]>(aba === 'decididas' ? `${base}?status=descartada` : null)
  const fontes = aba === 'pendentes' ? [pend] : [conf, desc]
  const lista = fontes.flatMap((f) => (Array.isArray(f.dados) ? f.dados : []))
  const erroLista = fontes.find((f) => f.erro)?.erro ?? null
  const carregando = fontes.some((f) => f.carregando)
  const recarregar = () => fontes.forEach((f) => f.recarregar())
  const [lancando, setLancando] = useState<PropostaAgenda | null>(null)
  const [descartando, setDescartando] = useState<PropostaAgenda | null>(null)
  const [tipo, setTipo] = useState('')
  const [data, setData] = useState('')
  const [justificativa, setJustificativa] = useState('')
  const { enviando, erro, ok, enviar } = useEnvio()

  const abrirLancar = (p: PropostaAgenda) => {
    setTipo(p.tipoEvento && TIPOS_PRAZO[p.tipoEvento] ? p.tipoEvento : '')
    setData('')
    setJustificativa('')
    setLancando(p)
  }
  const confirmar = () =>
    enviar(async () => {
      if (!lancando) return
      await chamar('POST', `${base}/${lancando.id}/confirmar`, { tipo, data: paraIsoSP(data), justificativa: justificativa.trim() })
      setLancando(null)
      recarregar()
      return 'Prazo lançado na agenda como provisório.'
    })
  const descartar = () =>
    enviar(async () => {
      if (!descartando) return
      await chamar('POST', `${base}/${descartando.id}/descartar`)
      setDescartando(null)
      recarregar()
      return 'Ato descartado.'
    })

  const nJust = justificativa.trim().length
  return (
    <Cartao>
      <div>
        <h2>Publicado no PNCP · confirme antes de lançar na agenda</h2>
        <Legenda>O sistema não calcula a data destes prazos: quem lança informa a data conferindo o ato.</Legenda>
      </div>
      <Abas
        rotulo="Atos do PNCP"
        ativa={aba}
        abas={[{ id: 'pendentes', rotulo: 'Pendentes' }, { id: 'decididas', rotulo: 'Decididas' }]}
        aoMudar={(a) => setBusca((ant) => { const n = new URLSearchParams(ant); n.set('atos', a); return n })}
      />
      <Aviso texto={erro ?? erroLista} />
      <Aviso tipo="info" texto={ok} />
      {carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {!carregando && !erroLista && lista.length === 0 ? (
        <Vazio>{aba === 'pendentes' ? 'Nenhum ato do PNCP aguardando confirmação.' : 'Nenhum ato decidido ainda.'}</Vazio>
      ) : null}
      <ul className="flex flex-col gap-3">
        {lista.map((p) => (
          <li key={p.id} className="flex flex-col gap-2 rounded-lg border border-secondary p-3">
            <div className="flex flex-wrap items-center gap-2">
              <strong className="text-sm text-primary">{ROTULO_ATO[p.tipo] ?? 'Ato publicado'}</strong>
              {p.confianca === 'provavel' ? (
                <span title="identificado pelo título do arquivo"><Etiqueta cor="aviso">provável</Etiqueta><span className="sr-only"> (identificado pelo título do arquivo)</span></span>
              ) : null}
              {p.status === 'confirmada' ? <Etiqueta cor="sucesso">Lançada</Etiqueta> : null}
              {p.status === 'descartada' ? <Etiqueta cor="cinza">Descartada</Etiqueta> : null}
              <Legenda>Data do ato: {dia(p.dataAto)}</Legenda>
              {p.decididoEm ? <Legenda>Decidida em {dataHoraSP(p.decididoEm)}</Legenda> : null}
            </div>
            {p.observacao ? <p className="text-xs text-tertiary [overflow-wrap:anywhere]"><bdi>{p.observacao}</bdi></p> : null}
            <div className="flex flex-wrap items-center gap-3">
              {p.linkPublico ? (
                <a href={p.linkPublico} target="_blank" rel="noopener noreferrer" className="text-xs font-medium text-brand-secondary underline outline-focus-ring focus-visible:outline-2 focus-visible:outline-offset-2">
                  Ver no PNCP<span className="sr-only"> (abre em nova aba)</span>
                </a>
              ) : null}
              {podeEditar && p.status === 'pendente' ? (
                <>
                  <Botao onClick={() => abrirLancar(p)}>Lançar prazo</Botao>
                  <Botao variante="secundario" onClick={() => setDescartando(p)}>Descartar</Botao>
                </>
              ) : null}
            </div>
          </li>
        ))}
      </ul>

      <Modal aberto={lancando !== null} titulo="Lançar prazo na agenda" aoFechar={() => setLancando(null)}>
        <Aviso tipo="atencao" texto="⚖️ A data não é calculada pelo sistema: as regras de prazo do jurídico ainda não foram validadas. O prazo entra na agenda como provisório." />
        <Selecao rotulo="Tipo de prazo" value={tipo} onChange={setTipo} opcoes={OPCOES_PRAZO} vazio="Escolha o tipo" />
        <Campo rotulo="Data e hora do prazo" type="datetime-local" value={data} onChange={setData} />
        <AreaTexto rotulo="Justificativa (mínimo 10 caracteres)" rows={3} value={justificativa} onChange={setJustificativa} maxLength={1000} dica={`${nJust}/1000`} />
        <Aviso texto={erro} />
        <div className="flex flex-wrap justify-end gap-2">
          <Botao variante="secundario" onClick={() => setLancando(null)}>Cancelar</Botao>
          <Botao carregando={enviando} disabled={!tipo || !data || nJust < 10} onClick={() => void confirmar()}>Lançar prazo</Botao>
        </div>
      </Modal>

      <Modal aberto={descartando !== null} titulo="Descartar ato do PNCP?" aoFechar={() => setDescartando(null)}>
        <p className="text-sm text-secondary">O ato some da lista de pendentes e nenhum prazo é criado. A decisão fica registrada.</p>
        <div className="flex flex-wrap justify-end gap-2">
          <Botao variante="secundario" onClick={() => setDescartando(null)}>Cancelar</Botao>
          <Botao variante="perigo" carregando={enviando} onClick={() => void descartar()}>Descartar</Botao>
        </div>
      </Modal>
    </Cartao>
  )
}
