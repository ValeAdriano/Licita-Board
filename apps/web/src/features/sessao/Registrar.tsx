import { useState } from 'react'
import { chamar } from '../../api/cliente'
import { AreaTexto, Aviso, Botao, Campo, Cartao, Legenda, Selecao } from '../../ui'
import { useEnvio } from '../acesso/conta/useEnvio'
import { horaSP, paraCampoLocal, paraIsoSP } from '../agenda/comum'
import { MARCO, nomeItem, pedeDecisao as pede, type Marco, type Painel, type TipoMarco } from './tipos'

const GRANDE = 'min-h-12 w-full'
// Estes pedem um dado ou uma confirmação; os outros são um toque só.
const COM_FORMULARIO = new Set<TipoMarco>(['prazo_intencao_aberto', 'arrematante_definido', 'intencao_manifestada', 'sessao_encerrada'])
const CONFIRMAR: Partial<Record<TipoMarco, string>> = {
  intencao_manifestada: 'Confirme só depois de manifestar no portal. O sistema não envia nada: ele conclui este prazo na agenda e abre o das razões.',
  sessao_encerrada: 'Com a sessão encerrada, um resultado desfavorável deixa de avisar na hora.',
}

// Botões da sessão: um toque registra a hora do servidor. A hora certa pode ser corrigida depois, no histórico.
export function Registrar({ empresaId, d, podeEditar, podeDecidir, aoMudar }: { empresaId: string; d: Painel; podeEditar: boolean; podeDecidir: boolean; aoMudar: () => void }) {
  const [aberto, setAberto] = useState<TipoMarco | 'nao_recorrer' | null>(null)
  const { enviando, erro, enviar } = useEnvio()
  const pedeDecisao = pede(d)
  const marcar = (marco: TipoMarco) => {
    if (COM_FORMULARIO.has(marco)) return setAberto(marco)
    void enviar(async () => { await chamar('POST', `/empresas/${empresaId}/acompanhamentos/${d.id}/sessao/marcos`, { marco }); aoMudar() })
  }
  const fechar = () => setAberto(null)
  const pronto = () => { fechar(); aoMudar() }
  const outros: TipoMarco[] = ['lances_encerrados', 'arrematante_definido', 'habilitacao_em_julgamento', 'sessao_suspensa', 'sessao_encerrada']
  if (!podeEditar && !(podeDecidir && pedeDecisao)) return null
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">O que aconteceu agora?</h2>
      <Aviso texto={erro} />
      {aberto === 'nao_recorrer' ? <NaoRecorrer empresaId={empresaId} d={d} aoFechar={fechar} aoSalvar={pronto} />
        : aberto ? <FormularioMarco key={aberto} empresaId={empresaId} d={d} tipo={aberto} aoFechar={fechar} aoSalvar={pronto} />
        : (
          <div className="flex flex-col gap-3">
            {podeEditar && !d.aberta ? <Botao className={GRANDE} carregando={enviando} onClick={() => marcar('sessao_aberta')}>Abrir sessão</Botao> : null}
            {podeEditar && (pedeDecisao || (d.aberta && d.evento === null)) ? <Botao className={GRANDE} variante={d.aberta && pedeDecisao ? 'primario' : 'secundario'} disabled={enviando} onClick={() => marcar('intencao_manifestada')}>Já manifestei a intenção no portal</Botao> : null}
            {podeDecidir && pedeDecisao ? <Botao className={GRANDE} variante="secundario" disabled={enviando} onClick={() => setAberto('nao_recorrer')}>Não vamos recorrer</Botao> : null}
            {podeEditar && d.aberta ? (
              <>
                <Botao className={GRANDE} variante={pedeDecisao ? 'secundario' : 'primario'} disabled={enviando} onClick={() => marcar('prazo_intencao_aberto')}>O pregoeiro abriu o prazo de intenção</Botao>
                <div className="grid gap-3 sm:grid-cols-2">{outros.map((m) => <Botao key={m} className={GRANDE} variante="secundario" disabled={enviando} onClick={() => marcar(m)}>{MARCO[m]}</Botao>)}</div>
              </>
            ) : null}
          </div>
        )}
    </Cartao>
  )
}

// Com mais de um prazo correndo, a pessoa diz qual: decidir um não encerra o outro. O escolhido é o que estava na tela, não o que abriu depois.
function QualPrazo({ d, valor, aoMudar }: { d: Painel; valor: string; aoMudar: (v: string) => void }) {
  if (d.prazos.length < 2) return null
  return <Selecao rotulo="De qual prazo?" value={valor} onChange={aoMudar} vazio="Escolha" opcoes={d.prazos.map((p) => ({ valor: p.id, rotulo: `${p.fim ? `Até ${horaSP(p.fim)}` : `Imediato, aberto às ${horaSP(p.abertoEm)}`}${p.participacaoId ? ` · ${nomeItem(d, p.participacaoId)?.slice(0, 50) ?? ''}` : ''}` }))} />
}

// Novo marco (com `tipo`) ou correção de um existente (com `marco`): a correção pede a hora.
export function FormularioMarco({ empresaId, d, tipo, marco, aoFechar, aoSalvar }: { empresaId: string; d: Painel; tipo: TipoMarco; marco?: Marco; aoFechar: () => void; aoSalvar: () => void }) {
  const [f, setF] = useState({
    quando: marco ? paraCampoLocal(marco.ocorridoEm) : '', duracao: String(marco?.duracaoMin ?? ''), item: marco?.participacaoId ?? '', classificacao: String(marco?.classificacao ?? ''),
    cnpj: marco?.arrematanteCnpj ?? '', nome: marco?.arrematanteNome ?? '', prazoId: d.prazos.length === 1 ? (d.prazos[0]?.id ?? '') : '',
  })
  const { enviando, erro, enviar } = useEnvio()
  const inteiro = (v: string, max: number) => v === '' || (/^\d{1,4}$/.test(v) && Number(v) >= 1 && Number(v) <= max)
  const prazo = tipo === 'prazo_intencao_aberto'
  const arrematante = tipo === 'arrematante_definido'
  const decide = tipo === 'intencao_manifestada' && !marco
  const valido = inteiro(f.duracao, 1440) && inteiro(f.classificacao, 999) && (!marco || f.quando !== '') && (!decide || d.prazos.length < 2 || f.prazoId !== '')
  const salvar = () => enviar(async () => {
    const corpo = {
      // hora não mexida volta como estava: o campo só tem minutos e cortaria os segundos do prazo
      ...(marco ? { ocorridoEm: f.quando === paraCampoLocal(marco.ocorridoEm) ? marco.ocorridoEm : paraIsoSP(f.quando), observacao: marco.observacao } : {}),
      ...(prazo ? { duracaoMin: f.duracao ? Number(f.duracao) : null, participacaoId: f.item || null } : {}),
      ...(decide ? { prazoId: f.prazoId || null } : {}),
      ...(arrematante ? { participacaoId: f.item || null, classificacao: f.classificacao ? Number(f.classificacao) : null, arrematanteCnpj: f.cnpj.trim() || null, arrematanteNome: f.nome.trim() || null } : {}),
    }
    await (marco
      ? chamar('POST', `/empresas/${empresaId}/sessao/marcos/${marco.id}/corrigir`, corpo)
      : chamar('POST', `/empresas/${empresaId}/acompanhamentos/${d.id}/sessao/marcos`, { marco: tipo, ...corpo }))
    aoSalvar()
  })
  return (
    <div className="flex flex-col gap-3 rounded-xl bg-secondary p-4">
      <h3 className="text-md font-semibold text-primary">{marco ? `Corrigir: ${MARCO[tipo]}` : MARCO[tipo]}</h3>
      {CONFIRMAR[tipo] && !marco ? <Legenda>{CONFIRMAR[tipo]}</Legenda> : null}
      <Aviso texto={erro} />
      {marco ? <Campo rotulo="Quando aconteceu (Brasília)" type="datetime-local" value={f.quando} onChange={(v) => setF({ ...f, quando: v })} dica="Nas últimas 24 horas." /> : null}
      {prazo ? <Campo rotulo="Duração mostrada no portal (minutos)" inputMode="numeric" autoComplete="off" autoFocus={!marco} value={f.duracao} onChange={(v) => setF({ ...f, duracao: v })} erro={!inteiro(f.duracao, 1440)} dica="Vazio se o portal não mostra: o aviso sai como imediato." /> : null}
      {decide ? <QualPrazo d={d} valor={f.prazoId} aoMudar={(v) => setF({ ...f, prazoId: v })} /> : null}
      {(prazo || arrematante) && d.itens.length > 0 ? <Selecao rotulo="Item (opcional)" value={f.item} onChange={(v) => setF({ ...f, item: v })} opcoes={[{ valor: '', rotulo: 'Não informar' }, ...d.itens.map((i) => ({ valor: i.participacaoId, rotulo: `Item ${i.numeroItem} · ${i.item.slice(0, 60)}` }))]} /> : null}
      {arrematante ? (
        <div className="grid gap-3 sm:grid-cols-2">
          <Campo rotulo="Nossa classificação (opcional)" inputMode="numeric" autoComplete="off" value={f.classificacao} onChange={(v) => setF({ ...f, classificacao: v })} erro={!inteiro(f.classificacao, 999)} />
          <Campo rotulo="CNPJ da arrematante (opcional)" autoComplete="off" value={f.cnpj} onChange={(v) => setF({ ...f, cnpj: v })} maxLength={20} />
          <Campo rotulo="Nome da arrematante (opcional)" autoComplete="off" value={f.nome} onChange={(v) => setF({ ...f, nome: v })} maxLength={200} />
        </div>
      ) : null}
      <div className="flex flex-wrap gap-3">
        <Botao className="min-h-12" carregando={enviando} disabled={!valido} onClick={() => void salvar()}>{marco ? 'Salvar correção' : prazo ? 'Registrar e avisar o jurídico' : 'Registrar'}</Botao>
        <Botao className="min-h-12" variante="secundario" disabled={enviando} onClick={aoFechar}>Cancelar</Botao>
      </div>
    </div>
  )
}

function NaoRecorrer({ empresaId, d, aoFechar, aoSalvar }: { empresaId: string; d: Painel; aoFechar: () => void; aoSalvar: () => void }) {
  const [just, setJust] = useState('')
  const [prazoId, setPrazoId] = useState(d.prazos.length === 1 ? (d.prazos[0]?.id ?? '') : '')
  const { enviando, erro, enviar } = useEnvio()
  return (
    <div className="flex flex-col gap-3 rounded-xl bg-secondary p-4">
      <h3 className="text-md font-semibold text-primary">Não vamos recorrer</h3>
      <Aviso texto={erro} />
      <QualPrazo d={d} valor={prazoId} aoMudar={setPrazoId} />
      <AreaTexto rotulo="Justificativa (mínimo 10 caracteres)" value={just} onChange={setJust} maxLength={1000} />
      <div className="flex flex-wrap gap-3">
        <Botao className="min-h-12" carregando={enviando} disabled={just.trim().length < 10 || (d.prazos.length > 1 && prazoId === '')} onClick={() => void enviar(async () => { await chamar('POST', `/empresas/${empresaId}/acompanhamentos/${d.id}/sessao/nao-recorrer`, { justificativa: just.trim(), prazoId: prazoId || null }); aoSalvar() })}>Registrar decisão</Botao>
        <Botao className="min-h-12" variante="secundario" disabled={enviando} onClick={aoFechar}>Cancelar</Botao>
      </div>
    </div>
  )
}
