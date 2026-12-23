import { useState } from 'react'
import { Link, useSearchParams } from 'react-router'
import { chamar } from '../api/cliente'
import { useEnvio } from '../features/acesso/conta/useEnvio'
import { useAcesso } from '../features/acesso/contexto'
import { useGet } from '../features/acesso/useGet'
import { type Amostra, CAUSA, type ItemAmostra, lerLinhas, META, nomeMes, percentual, ultimosMeses } from '../features/pesquisa/amostra'
import { quando } from '../features/pesquisa/formato'
import { AreaTexto, Aviso, Botao, CabecalhoPagina, Cartao, Etiqueta, Legenda, Linha, Modal, Pagina, Selecao, Vazio } from '../ui'

const LINK = 'rounded-xs text-sm font-semibold text-brand-secondary outline-focus-ring hover:underline focus-visible:outline-2 focus-visible:outline-offset-2'
const UFS = ['PR', 'SC', 'AC', 'AL', 'AM', 'AP', 'BA', 'CE', 'DF', 'ES', 'GO', 'MA', 'MG', 'MS', 'MT', 'PA', 'PB', 'PE', 'PI', 'RJ', 'RN', 'RO', 'RR', 'RS', 'SE', 'SP', 'TO']

// Amostra de cobertura (spec 04, RF-04.17), só da plataforma: cadastro dos editais conhecidos, medição do mês e causa dos não encontrados.
// Sem amostra ou sem apuração a cobertura é "não medida", nunca 100%.
export default function AmostraCobertura() {
  const { usuario } = useAcesso()
  const [params, setParams] = useSearchParams()
  const mes = params.get('mes')
  const p = useGet<Amostra>(usuario?.superadmin ? `/plataforma/pesquisa/amostra${mes ? `?mes=${encodeURIComponent(mes)}` : ''}` : null)
  if (!usuario?.superadmin) return <Vazio>Esta área é só da equipe da plataforma.</Vazio>
  const d = p.dados
  return (
    <Pagina larga>
      <CabecalhoPagina titulo="Amostra de cobertura" subtitulo={`Editais que a equipe sabe que existem, comparados com o que o sistema coletou. Meta: ${META}%.`} acoes={<Link className={LINK} to="/plataforma?aba=cobertura">Voltar à cobertura</Link>} />
      <Aviso texto={p.erro} />
      {!d && !p.erro ? <p role="status" className="text-sm text-tertiary">Carregando…</p> : null}
      {d && d.meses.length === 0 ? <Vazio>Não medida: ainda não há editais na amostra. Cadastre os primeiros abaixo.</Vazio> : null}
      {d?.mes && d.meses.length > 0 ? <Mes key={d.mes} d={d} mes={d.mes} aoTrocar={(m) => setParams({ mes: m })} recarregar={p.recarregar} /> : null}
      <Cadastro principal={d?.meses.length === 0} aoCadastrar={(m) => (m === mes ? p.recarregar() : setParams({ mes: m }))} />
    </Pagina>
  )
}

function Mes({ d, mes, aoTrocar, recarregar }: { d: Amostra; mes: string; aoTrocar: (mes: string) => void; recarregar: () => void }) {
  const apurar = useEnvio()
  const [alvo, setAlvo] = useState<ItemAmostra | null>(null)
  const apurados = d.itens.filter((i) => i.encontrado !== null)
  const achados = apurados.filter((i) => i.encontrado)
  const faltam = apurados.filter((i) => !i.encontrado)
  const semApurar = d.itens.filter((i) => i.encontrado === null)
  const causas = Object.entries(CAUSA).map(([c, rotulo]) => ({ rotulo, n: faltam.filter((i) => i.causa === c).length })).filter((c) => c.n > 0)
  const semCausa = faltam.filter((i) => !i.causa).length
  return (
    <>
      <Cartao>
        <div className="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
          <div className="sm:w-64"><Selecao rotulo="Mês de referência" value={mes} onChange={aoTrocar} opcoes={d.meses.map((m) => ({ valor: m, rotulo: nomeMes(m) }))} /></div>
          <Linha>
            <Botao variante="secundario" onClick={recarregar}>Atualizar</Botao>
            <Botao carregando={apurar.enviando} onClick={() => apurar.enviar(async () => { await chamar('POST', '/plataforma/pesquisa/cobertura/apurar', { mes }); return 'Medição pedida. O resultado aparece em instantes: use Atualizar.' })}>Medir agora</Botao>
          </Linha>
        </div>
        <Aviso texto={apurar.erro} /><Aviso tipo="info" texto={apurar.ok} />
        {apurados.length === 0 ? <Legenda>Não medida: {d.itens.length} na amostra, nenhum apurado ainda.</Legenda> : (
          <div className="flex flex-col gap-2">
            <p className="flex flex-wrap items-center gap-3 text-md text-primary">
              <strong className="text-display-xs font-semibold tabular-nums">{percentual(achados.length, apurados.length)}%</strong>
              <span>{achados.length} de {apurados.length} encontrados</span>
              <Etiqueta cor={achados.length * 100 >= apurados.length * META ? 'sucesso' : 'aviso'}>{achados.length * 100 >= apurados.length * META ? 'Dentro da meta' : 'Abaixo da meta'}</Etiqueta>
            </p>
            {semApurar.length ? <Legenda>{semApurar.length} ainda sem apuração ficam fora da conta.</Legenda> : null}
            {faltam.length ? <Legenda>Causas: {[...causas.map((c) => `${c.rotulo} (${c.n})`), ...(semCausa ? [`a classificar (${semCausa})`] : [])].join(', ')}.</Legenda> : null}
          </div>
        )}
      </Cartao>
      <Lista titulo="Não encontrados" itens={faltam} aoClassificar={setAlvo} />
      <Lista titulo="Aguardando apuração" itens={semApurar} />
      <Lista titulo="Encontrados" itens={achados} />
      {alvo ? <Classificar item={alvo} aoFechar={() => setAlvo(null)} aoGravar={() => { setAlvo(null); recarregar() }} /> : null}
    </>
  )
}

function Lista({ titulo, itens, aoClassificar }: { titulo: string; itens: ItemAmostra[]; aoClassificar?: (i: ItemAmostra) => void }) {
  if (itens.length === 0) return null
  return (
    <section className="flex flex-col gap-3" aria-label={titulo}>
      <h2 className="text-lg font-semibold text-primary">{titulo} ({itens.length})</h2>
      <ul className="flex flex-col divide-y divide-secondary overflow-hidden rounded-xl bg-primary shadow-xs ring-1 ring-secondary">
        {itens.map((i) => (
          <li key={i.id} className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between">
            <div className="flex min-w-0 flex-col gap-1 [overflow-wrap:anywhere]">
              <strong className="text-sm text-primary"><bdi>{i.orgaoNome ?? i.referencia}</bdi></strong>
              <Legenda>{i.uf}{i.orgaoNome ? <> · <bdi>{i.referencia}</bdi></> : null}{i.apuradoEm ? ` · apurado em ${quando(i.apuradoEm)}` : ''}</Legenda>
              {i.causa ? <Legenda>{CAUSA[i.causa] ?? i.causa}{i.causaDetalhe ? <>: <bdi>{i.causaDetalhe}</bdi></> : null}</Legenda> : null}
              {i.editalId ? <Link className={LINK} to={`/editais/${i.editalId}`}>Abrir o edital</Link> : null}
            </div>
            {aoClassificar ? <Botao variante="secundario" aria-label={`${i.causa ? 'Mudar a causa' : 'Classificar a causa'}: ${i.orgaoNome ?? i.referencia}`} onClick={() => aoClassificar(i)}>{i.causa ? 'Mudar a causa' : 'Classificar a causa'}</Botao> : null}
          </li>
        ))}
      </ul>
    </section>
  )
}

function Classificar({ item, aoFechar, aoGravar }: { item: ItemAmostra; aoFechar: () => void; aoGravar: () => void }) {
  const [causa, setCausa] = useState(item.causa ?? '')
  const [detalhe, setDetalhe] = useState(item.causaDetalhe ?? '')
  const { enviando, erro, enviar } = useEnvio()
  const gravar = () => enviar(async () => {
    await chamar('POST', `/plataforma/pesquisa/cobertura/resultados/${item.resultadoId}/causa`, { causa, detalhe: detalhe.trim() || null })
    aoGravar()
  })
  return (
    <Modal aberto titulo="Por que não foi encontrado?" aoFechar={aoFechar}>
      <Legenda><bdi>{item.orgaoNome ?? item.referencia}</bdi></Legenda>
      <Selecao rotulo="Causa" value={causa} onChange={setCausa} vazio="Escolha a causa" opcoes={Object.entries(CAUSA).map(([valor, rotulo]) => ({ valor, rotulo }))} />
      <AreaTexto rotulo="Detalhe (opcional)" value={detalhe} onChange={setDetalhe} rows={3} maxLength={500} />
      <Aviso texto={erro} />
      <Linha><Botao carregando={enviando} disabled={!causa} onClick={gravar}>Salvar a causa</Botao><Botao variante="secundario" onClick={aoFechar}>Cancelar</Botao></Linha>
    </Modal>
  )
}

function Cadastro({ principal, aoCadastrar }: { principal: boolean; aoCadastrar: (mes: string) => void }) {
  const meses = ultimosMeses()
  const [mes, setMes] = useState(meses[0]!)
  const [uf, setUf] = useState('PR')
  const [texto, setTexto] = useState('')
  const { enviando, erro, ok, enviar } = useEnvio()
  const { itens, invalidas } = lerLinhas(texto)
  const gravar = () => enviar(async () => {
    const r = await chamar<{ cadastrados: number; repetidos: number }>('POST', '/plataforma/pesquisa/amostra', { mes, itens: itens.map((i) => ({ ...i, uf })) })
    setTexto('')
    aoCadastrar(mes)
    return `${r.cadastrados} cadastrados${r.repetidos ? `, ${r.repetidos} já estavam na amostra` : ''}.`
  })
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Cadastrar editais na amostra</h2>
      <Legenda>Use só editais reais, levantados fora do sistema: escolher entre os que ele já coletou daria uma cobertura falsa.</Legenda>
      <div className="grid gap-4 sm:grid-cols-2">
        <Selecao rotulo="Mês de referência do lote" value={mes} onChange={setMes} opcoes={meses.map((m) => ({ valor: m, rotulo: nomeMes(m) }))} />
        <Selecao rotulo="Estado do lote" value={uf} onChange={setUf} opcoes={UFS.map((u) => ({ valor: u, rotulo: u }))} />
      </div>
      <AreaTexto rotulo="Editais, um por linha" value={texto} onChange={setTexto} rows={6} maxLength={100_000} dica="Link do edital no PNCP ou número de controle. Para mostrar o órgão, escreva ponto e vírgula e o nome." />
      {invalidas.length ? <Aviso tipo="atencao" texto={`Sem link ou número do PNCP: ${invalidas.length > 1 ? 'linhas' : 'linha'} ${invalidas.slice(0, 10).join(', ')}${invalidas.length > 10 ? '…' : ''}. Corrija antes de cadastrar.`} /> : null}
      {itens.length > 500 ? <Aviso tipo="atencao" texto="São no máximo 500 editais por vez." /> : null}
      <Aviso texto={erro} /><Aviso tipo="info" texto={ok} />
      <Linha><Botao variante={principal ? 'primario' : 'secundario'} carregando={enviando} disabled={itens.length === 0 || itens.length > 500 || invalidas.length > 0} onClick={gravar}>{itens.length ? `Cadastrar ${itens.length}` : 'Cadastrar'}</Botao></Linha>
    </Cartao>
  )
}
