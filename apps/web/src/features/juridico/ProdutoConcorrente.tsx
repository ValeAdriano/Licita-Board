import { useState } from 'react'
import { Aviso, Botao, Campo, Etiqueta, Legenda, Selecao } from '../../ui'
import { exigido } from '../analise/tipos'
import { ehDecimal, paraCampo, paraDecimal } from '../precos/formato'
import { Situacao } from './Situacao'

export interface RequisitoConcorrente {
  requisitoId: string; nome: string; operador: string; valorNumero: string | null; valorMax: string | null; valorTexto: string | null; unidadeId: string | null; obrigatorio: boolean; citacaoEdital: string; pagina: number | null
  conferenciaId: string | null; numero: string | null; texto: string | null; sim: boolean | null; ofertaUnidadeId: string | null; prova: string | null; situacao: string | null; aviso: string | null
}
export type Unidades = { id: string; simbolo: string; grandeza: string }[]
interface Props {
  parecerId: string; requisitos: RequisitoConcorrente[]; unidades: Unidades; editar: boolean; enviando: boolean; aberto: string | null; setAberto: (v: string | null) => void
  gravar: (metodo: 'PUT' | 'DELETE', caminho: string, corpo?: object) => void
  criarAchado: (tipo: string, descricao: string, prova: string | null, citacaoEdital?: string) => void
}

// Produto da concorrente contra os requisitos da análise técnica (10.4). A pessoa informa o que está na proposta ou na ficha dela; o servidor compara
// com as mesmas regras do nosso produto. Texto diferente do edital nunca vira falha sozinho: depende de conferência.
export function ProdutoConcorrente({ parecerId, requisitos, unidades, editar, enviando, aberto, setAberto, gravar, criarAchado }: Props) {
  const ofertado = (r: RequisitoConcorrente) => (r.sim !== null ? (r.sim ? 'tem' : 'não tem') : r.numero !== null ? `${paraCampo(r.numero)} ${unidades.find((u) => u.id === r.ofertaUnidadeId)?.simbolo ?? ''}`.trim() : r.texto)
  return <>
    <h3 className="text-sm font-semibold text-primary">Produto da concorrente{requisitos.length ? ` (${requisitos.filter((r) => r.conferenciaId).length} de ${requisitos.length} conferidos)` : ''}</h3>
    {requisitos.length === 0 ? <p className="text-sm text-tertiary">Este item não tem requisitos com citação do edital. Cadastre na análise técnica do item.</p> : <Legenda>Os requisitos são os da análise técnica do item. Informe o que a proposta ou a ficha técnica dela diz e onde está.</Legenda>}
    <ul className="flex flex-col divide-y divide-secondary">
      {requisitos.map((r) => (
        <li key={r.requisitoId} aria-label={r.nome} className="flex flex-col gap-2 py-3">
          <div className="flex flex-wrap items-center gap-2"><span className="min-w-0 text-sm font-medium text-primary [overflow-wrap:anywhere]"><bdi>{r.nome}</bdi></span>{r.obrigatorio ? null : <Etiqueta cor="cinza">Opcional</Etiqueta>}<Situacao iniciada={!!r.conferenciaId} valor={r.situacao} /></div>
          <Legenda><span className="[overflow-wrap:anywhere]">{r.obrigatorio ? 'Edital exige' : 'Edital pede'}: {exigido(r, unidades)}{r.conferenciaId ? <> · ela oferece: <bdi>{ofertado(r)}</bdi></> : null}</span></Legenda>
          <Legenda><span className="[overflow-wrap:anywhere]">“<bdi>{r.citacaoEdital}</bdi>”{r.pagina ? ` · página ${r.pagina}` : ''}</span></Legenda>
          {r.prova ? <Legenda>Onde está: <bdi className="[overflow-wrap:anywhere]">{r.prova}</bdi></Legenda> : null}
          {r.aviso ? <p className="text-sm text-warning-primary">{r.aviso}</p> : null}
          {aberto === r.requisitoId ? (
            <Formulario r={r} unidades={unidades} enviando={enviando} cancelar={() => setAberto(null)} salvar={(corpo) => gravar('PUT', `${parecerId}/requisitos/${r.requisitoId}`, corpo)} />
          ) : editar ? (
            <div className="flex flex-wrap gap-3">
              <Botao variante="texto" aria-label={`${r.conferenciaId ? 'Alterar' : 'Conferir'}: ${r.nome}`} onClick={() => setAberto(r.requisitoId)}>{r.conferenciaId ? 'Alterar' : 'Conferir'}</Botao>
              {r.situacao === 'nao_atende' ? <Botao variante="texto" aria-label={`Criar achado: ${r.nome}`} carregando={enviando} onClick={() => criarAchado('produto_tecnico', `${r.nome}: a concorrente oferece ${ofertado(r)}; o edital exige ${exigido(r, unidades)}`, r.prova, r.citacaoEdital)}>Criar achado</Botao> : null}
              {r.conferenciaId ? <Botao variante="texto" aria-label={`Desfazer a conferência: ${r.nome}`} carregando={enviando} onClick={() => gravar('DELETE', `conferencias/${r.conferenciaId}`)}>Desfazer</Botao> : null}
            </div>
          ) : null}
        </li>
      ))}
    </ul>
  </>
}

function Formulario({ r, unidades, enviando, salvar, cancelar }: { r: RequisitoConcorrente; unidades: Unidades; enviando: boolean; salvar: (corpo: object) => void; cancelar: () => void }) {
  const forma = r.operador === 'sim' || r.operador === 'nao' ? 'sim' : r.operador === 'contem' || r.valorNumero === null ? 'texto' : 'numero'
  const grandeza = unidades.find((u) => u.id === r.unidadeId)?.grandeza
  const [f, setF] = useState({ valor: forma === 'sim' ? (r.sim === null ? '' : r.sim ? 'sim' : 'nao') : forma === 'numero' ? paraCampo(r.numero) : r.texto ?? '', unidade: r.ofertaUnidadeId ?? r.unidadeId ?? '', prova: r.prova ?? '' })
  const numero = f.valor.trim().replace(/^-/, '')
  const valido = f.prova.trim().length >= 3 && (forma === 'numero' ? ehDecimal(numero) : f.valor.trim() !== '')
  return (
    <form className="flex flex-col gap-3" onSubmit={(e) => { e.preventDefault(); salvar({ numero: forma === 'numero' ? paraDecimal(f.valor) : null, texto: forma === 'texto' ? f.valor.trim() : null, sim: forma === 'sim' ? f.valor === 'sim' : null, unidadeId: forma === 'numero' ? f.unidade || null : null, prova: f.prova.trim() }) }}>
      {forma === 'sim' ? <Selecao rotulo="O produto dela tem?" value={f.valor} vazio="Escolha" opcoes={[{ valor: 'sim', rotulo: 'Sim' }, { valor: 'nao', rotulo: 'Não' }]} onChange={(v) => setF({ ...f, valor: v })} /> : null}
      {forma === 'texto' ? <Campo rotulo="O que ela oferece" value={f.valor} onChange={(v) => setF({ ...f, valor: v })} maxLength={500} /> : null}
      {forma === 'numero' ? (
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <Campo rotulo="Valor oferecido por ela" inputMode="decimal" autoComplete="off" value={f.valor} onChange={(v) => setF({ ...f, valor: v })} />
          {grandeza ? <Selecao rotulo="Unidade" value={f.unidade} opcoes={unidades.filter((u) => u.grandeza === grandeza).map((u) => ({ valor: u.id, rotulo: u.simbolo }))} onChange={(v) => setF({ ...f, unidade: v })} /> : null}
        </div>
      ) : null}
      {forma === 'numero' && f.valor.trim() !== '' && !ehDecimal(numero) ? <Aviso tipo="atencao" texto="Escreva o número com vírgula decimal e até 4 casas, por exemplo 1.500,00 ou 0,5." /> : null}
      <Campo rotulo="Onde está (documento e página)" value={f.prova} onChange={(v) => setF({ ...f, prova: v })} maxLength={1000} required />
      <div className="flex flex-wrap gap-3"><Botao type="submit" carregando={enviando} disabled={!valido}>Salvar conferência</Botao><Botao variante="texto" onClick={cancelar}>Cancelar</Botao></div>
    </form>
  )
}
