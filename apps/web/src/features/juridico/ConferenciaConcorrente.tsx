import { useEffect, useEffectEvent, useRef, useState } from 'react'
import { chamar } from '../../api/cliente'
import { Aviso, Botao, Caixa, Campo, Cartao, Etiqueta, Legenda, Selecao } from '../../ui'
import { useEnvio } from '../acesso/conta/useEnvio'
import { ehDecimal, paraCampo, paraDecimal } from '../precos/formato'

export interface ExigenciaConcorrente {
  exigenciaId: string; nome: string; pasta: string; conferenciaId: string | null; apresentado: boolean | null; validade: string | null; semVencimento: boolean | null
  prova: string | null; situacao: string | null; sessao: string | null; aviso: string | null
}
export interface NumeroConcorrente {
  id: string; rotulo: string; numerador: string; denominador: string; sentido: 'minimo' | 'maximo'; limite: string; apurado: string | null; prova: string | null; situacao: string | null
}

const SITUACAO: Record<string, ['cinza' | 'aviso' | 'sucesso' | 'erro', string]> = {
  valido: ['sucesso', 'Válido na sessão'], vencido: ['erro', 'Vencido na sessão'], ausente: ['erro', 'Não apresentado'], depende_conferencia: ['aviso', 'Depende de conferência'],
  atende: ['sucesso', 'Atende ao edital'], nao_atende: ['erro', 'Não atende ao edital'],
}
const TIPO_POR_PASTA: Record<string, string> = { fiscal_trabalhista: 'certidao', economico_financeira: 'economico_financeiro', tecnica: 'atestado' }
const LIMITE = { minimo: 'mínimo', maximo: 'máximo' } as const
const data = (v: string | null) => (v ? v.split('-').reverse().join('/') : '—')
const nulo = (v: string) => v.trim() || null

// Habilitação da concorrente contra o que o edital exige (10.4). A pessoa informa o que viu nos documentos; quem compara é o servidor, com a data da
// sessão. Nada aqui classifica a falha nem recomenda recorrer.
export function ConferenciaConcorrente({ base, parecerId, exigencias, numeros, editar, recarregar }: { base: string; parecerId: string; exigencias: ExigenciaConcorrente[]; numeros: NumeroConcorrente[]; editar: boolean; recarregar: () => void }) {
  const { enviando, erro, ok, enviar } = useEnvio()
  const [aberto, setAberto] = useState<string | null>(null)
  const tentativas = useRef(0)
  const reler = useEffectEvent(recarregar)
  const calculando = exigencias.some((e) => e.conferenciaId && !e.situacao) || numeros.some((n) => !n.situacao)
  useEffect(() => {
    if (!calculando || tentativas.current >= 5) return
    const t = setTimeout(() => { tentativas.current++; reler() }, 2500)
    return () => clearTimeout(t)
  }, [exigencias, numeros, calculando])
  const gravar = (metodo: 'PUT' | 'POST' | 'DELETE', caminho: string, corpo?: object) => void enviar(async () => { await chamar(metodo, `${base}/${caminho}`, corpo); tentativas.current = 0; setAberto(null); recarregar() })
  const criarAchado = (tipo: string, descricao: string, prova: string | null) => void enviar(async () => {
    await chamar('POST', `${base}/${parecerId}/achados`, { tipo, descricao: descricao.slice(0, 600), prova })
    recarregar()
    return 'Achado criado abaixo. Confira o tipo, o fundamento e a classificação.'
  })
  const conferidas = exigencias.filter((e) => e.conferenciaId).length
  return (
    <Cartao>
      <h2>Habilitação da concorrente</h2>
      <Legenda>Informe o que está nos documentos dela. O sistema compara com a data da sessão e com os limites do edital; o que você não conferiu não conta como falta.</Legenda>
      <Aviso texto={erro} /><Aviso tipo="info" texto={ok} />
      {calculando ? <div className="flex flex-wrap items-center gap-3"><Legenda>Calculando o que você informou…</Legenda><Botao variante="texto" onClick={recarregar}>Atualizar</Botao></div> : null}
      <h3 className="text-sm font-semibold text-primary">Documentos exigidos no edital{exigencias.length ? ` (${conferidas} de ${exigencias.length} conferidos)` : ''}</h3>
      {exigencias.length === 0 ? <p className="text-sm text-tertiary">O edital não tem exigências cadastradas. Cadastre em Acompanhamento → Documentos do edital.</p> : null}
      <ul className="flex flex-col divide-y divide-secondary">
        {exigencias.map((e) => {
          const falha = e.situacao === 'ausente' || e.situacao === 'vencido'
          return (
            <li key={e.exigenciaId} aria-label={e.nome} className="flex flex-col gap-2 py-3">
              <div className="flex flex-wrap items-center gap-2"><span className="min-w-0 text-sm font-medium text-primary [overflow-wrap:anywhere]">{e.nome}</span><Situacao iniciada={!!e.conferenciaId} valor={e.situacao} /></div>
              {e.apresentado ? <Legenda>{e.semVencimento ? 'Sem vencimento' : `Validade: ${data(e.validade)}`}{e.sessao ? ` · sessão: ${data(e.sessao)}` : ''}</Legenda> : null}
              {e.prova ? <Legenda>Onde está: <bdi className="[overflow-wrap:anywhere]">{e.prova}</bdi></Legenda> : null}
              {e.aviso ? <p className="text-sm text-warning-primary">{e.aviso}</p> : null}
              {aberto === e.exigenciaId ? (
                <FormDocumento inicial={e} enviando={enviando} cancelar={() => setAberto(null)} salvar={(corpo) => gravar('PUT', `${parecerId}/exigencias/${e.exigenciaId}`, corpo)} />
              ) : editar ? (
                <div className="flex flex-wrap gap-3">
                  <Botao variante="texto" aria-label={`${e.conferenciaId ? 'Alterar' : 'Conferir'}: ${e.nome}`} onClick={() => setAberto(e.exigenciaId)}>{e.conferenciaId ? 'Alterar' : 'Conferir'}</Botao>
                  {falha ? <Botao variante="texto" aria-label={`Criar achado: ${e.nome}`} carregando={enviando} onClick={() => criarAchado(TIPO_POR_PASTA[e.pasta] ?? 'outro', e.situacao === 'ausente' ? `${e.nome}: não apresentado na habilitação` : `${e.nome}: vencido na data da sessão (validade ${data(e.validade)}, sessão ${data(e.sessao)})`, e.prova)}>Criar achado</Botao> : null}
                  {e.conferenciaId ? <Botao variante="texto" aria-label={`Desfazer a conferência: ${e.nome}`} carregando={enviando} onClick={() => gravar('DELETE', `conferencias/${e.conferenciaId}`)}>Desfazer</Botao> : null}
                </div>
              ) : null}
            </li>
          )
        })}
      </ul>
      <h3 className="text-sm font-semibold text-primary">Índices e quantidades</h3>
      <Legenda>Balanço, atestados e outros números que o edital limita. Use a fórmula que está no edital: o sistema só faz a conta e compara, sem arredondar.</Legenda>
      <ul className="flex flex-col divide-y divide-secondary">
        {numeros.map((n) => (
          <li key={n.id} aria-label={n.rotulo} className="flex flex-col gap-2 py-3">
            <div className="flex flex-wrap items-center gap-2"><span className="min-w-0 text-sm font-medium text-primary [overflow-wrap:anywhere]">{n.rotulo}</span><Situacao iniciada valor={n.situacao} /></div>
            <Legenda><span className="tabular-nums [overflow-wrap:anywhere]">{paraCampo(n.numerador)}{n.denominador === '1' ? '' : ` ÷ ${paraCampo(n.denominador)}${n.apurado ? ` = ${paraCampo(n.apurado)}` : ''}`} · {LIMITE[n.sentido]} do edital: {paraCampo(n.limite)}</span></Legenda>
            {n.denominador === '0' ? <p className="text-sm text-warning-primary">Divisão por zero: confira o balanço.</p> : null}
            {n.prova ? <Legenda>Onde está: <bdi className="[overflow-wrap:anywhere]">{n.prova}</bdi></Legenda> : null}
            {aberto === n.id ? (
              <FormNumero inicial={n} enviando={enviando} cancelar={() => setAberto(null)} salvar={(corpo) => gravar('PUT', `${parecerId}/numeros/${n.id}`, corpo)} />
            ) : editar ? (
              <div className="flex flex-wrap gap-3">
                <Botao variante="texto" aria-label={`Alterar: ${n.rotulo}`} onClick={() => setAberto(n.id)}>Alterar</Botao>
                {n.situacao === 'nao_atende' ? <Botao variante="texto" aria-label={`Criar achado: ${n.rotulo}`} carregando={enviando} onClick={() => criarAchado('outro', `${n.rotulo}: ${paraCampo(n.apurado)} apurado, ${LIMITE[n.sentido]} de ${paraCampo(n.limite)} no edital`, n.prova)}>Criar achado</Botao> : null}
                <Botao variante="texto" aria-label={`Remover: ${n.rotulo}`} carregando={enviando} onClick={() => gravar('DELETE', `conferencias/${n.id}`)}>Remover</Botao>
              </div>
            ) : null}
          </li>
        ))}
      </ul>
      {aberto === 'novo' ? <FormNumero enviando={enviando} cancelar={() => setAberto(null)} salvar={(corpo) => gravar('POST', `${parecerId}/numeros`, corpo)} />
        : editar ? <div><Botao variante="secundario" onClick={() => setAberto('novo')}>Comparar um número</Botao></div> : null}
    </Cartao>
  )
}

function Situacao({ iniciada, valor }: { iniciada: boolean; valor: string | null }) {
  const [cor, rotulo] = !iniciada ? (['cinza', 'Não conferido'] as const) : valor ? (SITUACAO[valor] ?? (['cinza', valor] as const)) : (['cinza', 'Calculando…'] as const)
  return <Etiqueta cor={cor}>{rotulo}</Etiqueta>
}

function FormDocumento({ inicial, enviando, salvar, cancelar }: { inicial: ExigenciaConcorrente; enviando: boolean; salvar: (corpo: object) => void; cancelar: () => void }) {
  const [f, setF] = useState({ apresentado: inicial.apresentado === null ? '' : inicial.apresentado ? 'sim' : 'nao', validade: inicial.validade ?? '', semVencimento: inicial.semVencimento ?? false, prova: inicial.prova ?? '' })
  const sim = f.apresentado === 'sim'
  return (
    <form className="flex flex-col gap-3" onSubmit={(e) => { e.preventDefault(); salvar({ apresentado: sim, validade: sim && !f.semVencimento ? f.validade || null : null, semVencimento: sim && f.semVencimento, prova: nulo(f.prova) }) }}>
      <Selecao rotulo="A concorrente apresentou?" value={f.apresentado} vazio="Escolha" opcoes={[{ valor: 'sim', rotulo: 'Sim' }, { valor: 'nao', rotulo: 'Não' }]} onChange={(v) => setF({ ...f, apresentado: v })} />
      {sim ? <>
        <Caixa rotulo="Documento sem vencimento" marcado={f.semVencimento} onChange={(v) => setF({ ...f, semVencimento: v })} />
        {f.semVencimento ? null : <Campo rotulo="Validade" type="date" value={f.validade} onChange={(v) => setF({ ...f, validade: v })} dica="Sem a validade, fica como “depende de conferência”." />}
      </> : null}
      <Campo rotulo="Onde está (documento e página)" value={f.prova} onChange={(v) => setF({ ...f, prova: v })} maxLength={1000} />
      <div className="flex flex-wrap gap-3"><Botao type="submit" carregando={enviando} disabled={!f.apresentado}>Salvar conferência</Botao><Botao variante="texto" onClick={cancelar}>Cancelar</Botao></div>
    </form>
  )
}

function FormNumero({ inicial, enviando, salvar, cancelar }: { inicial?: NumeroConcorrente; enviando: boolean; salvar: (corpo: object) => void; cancelar: () => void }) {
  const [f, setF] = useState({ rotulo: inicial?.rotulo ?? '', numerador: paraCampo(inicial?.numerador ?? null), denominador: paraCampo(inicial?.denominador ?? '1'), sentido: inicial?.sentido ?? 'minimo', limite: paraCampo(inicial?.limite ?? null), prova: inicial?.prova ?? '' })
  const numeros = [f.numerador.trim().replace(/^-/, ''), f.denominador, f.limite] // só o valor dela pode ser negativo (patrimônio líquido)
  const valido = f.rotulo.trim().length >= 3 && numeros.every((v) => ehDecimal(v))
  const duvidoso = numeros.some((v) => v.trim() !== '' && !ehDecimal(v))
  return (
    <form className="flex flex-col gap-3" onSubmit={(e) => { e.preventDefault(); salvar({ rotulo: f.rotulo.trim(), numerador: paraDecimal(f.numerador), denominador: paraDecimal(f.denominador), sentido: f.sentido, limite: paraDecimal(f.limite), prova: nulo(f.prova) }) }}>
      <Campo rotulo="O que está sendo comparado" value={f.rotulo} onChange={(v) => setF({ ...f, rotulo: v })} maxLength={200} dica="Ex.: liquidez geral, unidades no atestado." />
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
        <Campo rotulo="Valor da concorrente" inputMode="decimal" value={f.numerador} onChange={(v) => setF({ ...f, numerador: v })} />
        <Campo rotulo="Dividido por" inputMode="decimal" value={f.denominador} onChange={(v) => setF({ ...f, denominador: v })} dica="Deixe 1 se não houver divisão." />
        <Selecao rotulo="O edital fixa um" value={f.sentido} opcoes={[{ valor: 'minimo', rotulo: 'Mínimo' }, { valor: 'maximo', rotulo: 'Máximo' }]} onChange={(v) => setF({ ...f, sentido: v as 'minimo' | 'maximo' })} />
        <Campo rotulo="Limite do edital" inputMode="decimal" value={f.limite} onChange={(v) => setF({ ...f, limite: v })} />
      </div>
      {duvidoso ? <Aviso tipo="atencao" texto="Escreva os números com vírgula decimal e até 4 casas, por exemplo 1.500,00 ou 0,5." /> : null}
      <Campo rotulo="Onde está (documento e página)" value={f.prova} onChange={(v) => setF({ ...f, prova: v })} maxLength={1000} />
      <div className="flex flex-wrap gap-3"><Botao type="submit" carregando={enviando} disabled={!valido}>Salvar número</Botao><Botao variante="texto" onClick={cancelar}>Cancelar</Botao></div>
    </form>
  )
}
