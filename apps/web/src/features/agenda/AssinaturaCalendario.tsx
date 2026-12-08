import { useState } from 'react'
import { chamar } from '../../api/cliente'
import { Aviso, Botao, Campo, Legenda } from '../../ui'
import { useEnvio } from '../acesso/conta/useEnvio'
import { useGet } from '../acesso/useGet'
import { useReautenticacao } from '../acesso/useReautenticacao'
import { dataSP } from './comum'

type Assinatura = { ativa: false } | { ativa: true; criadaEm: string; ultimoUsoEm: string | null }

// Link de assinatura do calendário (.ics por pessoa, spec 13 §5.1): o URL só aparece na hora em que é gerado.
export function AssinaturaCalendario({ empresaId }: { empresaId: string }) {
  const [aberto, setAberto] = useState(false)
  const [url, setUrl] = useState<string | null>(null)
  const [copiado, setCopiado] = useState(false)
  const [confirmando, setConfirmando] = useState(false)
  const caminho = `/empresas/${empresaId}/calendario/assinatura`
  const ass = useGet<Assinatura>(aberto ? caminho : null)
  const { enviando, erro, enviar } = useEnvio()
  const reaut = useReautenticacao('calendario_assinatura', 'Gerar o link do calendário é uma operação sensível. Confirme com o código do autenticador.', ['Gerar link pessoal do calendário'])

  const gerar = () => void enviar(async () => {
    await reaut.executar(async (stepUp) => {
      const r = await chamar<{ url: string }>('POST', caminho, { stepUp })
      setUrl(r.url); setCopiado(false); setConfirmando(false); ass.recarregar()
    })
  })
  const desativar = () => void enviar(async () => { await chamar('DELETE', caminho); setUrl(null); setConfirmando(false); ass.recarregar() })
  const copiar = async () => { await navigator.clipboard.writeText(url ?? ''); setCopiado(true) }
  const dados = ass.dados

  return (
    <section className="flex flex-col gap-3 rounded-xl bg-primary p-4 shadow-xs ring-1 ring-secondary md:p-6" aria-labelledby="h-assinar">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 id="h-assinar">Assinar no seu calendário</h2>
        <Botao variante="secundario" onClick={() => setAberto(!aberto)}>{aberto ? 'Fechar' : 'Assinar no calendário'}</Botao>
      </div>
      {aberto ? (
        <div className="flex flex-col gap-3">
          <Legenda>Google Agenda, Apple Calendário e Outlook atualizam sozinhos. O calendário mostra só “Prazo · tipo” e um link (sem órgão nem valor). O link é pessoal: não compartilhe.</Legenda>
          <Aviso texto={erro ?? ass.erro} />
          {ass.carregando ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
          {url ? (
            <div className="flex flex-col gap-3">
              <Campo rotulo="Seu link do calendário" value={url} readOnly spellCheck={false} />
              <div className="flex flex-wrap items-center gap-3">
                <Botao onClick={() => void copiar()}>Copiar</Botao>
                <span role="status" className="text-sm text-success-primary">{copiado ? 'Copiado' : ''}</span>
              </div>
              <Aviso tipo="atencao" texto="Guarde agora: o link não aparece de novo." />
              <ul className="list-disc pl-5 text-sm text-tertiary">
                <li>Google Agenda: Outras agendas → De URL.</li>
                <li>Apple Calendário: Arquivo → Nova assinatura de calendário.</li>
                <li>Outlook: Adicionar calendário → Assinar da Web.</li>
              </ul>
            </div>
          ) : null}
          {dados && !dados.ativa ? <div><Botao carregando={enviando} onClick={gerar}>Gerar link</Botao></div> : null}
          {dados?.ativa ? (
            <div className="flex flex-col gap-3">
              <p className="text-sm text-secondary">Ativa desde {dataSP(dados.criadaEm)} · último uso {dados.ultimoUsoEm ? dataSP(dados.ultimoUsoEm) : 'nunca'}</p>
              {confirmando ? <Aviso tipo="atencao" texto="Gerar um novo link faz o antigo parar de funcionar: reassine nos seus aplicativos." /> : null}
              <div className="flex flex-wrap gap-3">
                {confirmando ? <>
                  <Botao carregando={enviando} onClick={gerar}>Confirmar novo link</Botao>
                  <Botao variante="texto" onClick={() => setConfirmando(false)}>Cancelar</Botao>
                </> : <Botao variante="secundario" onClick={() => setConfirmando(true)}>Gerar novo link</Botao>}
                <Botao variante="perigo" carregando={enviando} onClick={desativar}>Desativar</Botao>
              </div>
            </div>
          ) : null}
          {reaut.modal}
        </div>
      ) : null}
    </section>
  )
}
