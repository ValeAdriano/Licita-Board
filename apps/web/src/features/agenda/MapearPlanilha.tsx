import { useState } from 'react'
import { Aviso, Botao, Cartao, Legenda, Selecao } from '../../ui'
import { CAMPOS_EDITAL, CAMPOS_EXTRAS, faltaNoMapeamento, type Importacao } from './importacao'

// Passo 2: qual coluna da planilha é cada campo. O sistema sugere pelo título; a pessoa confere com o exemplo da primeira linha.
export function MapearPlanilha({ importacao: imp, enviando, aoConfirmar }: { importacao: Importacao; enviando: boolean; aoConfirmar: (m: Record<string, number>) => void }) {
  const [mapa, setMapa] = useState(imp.mapeamento)
  const falta = faltaNoMapeamento(mapa)
  const opcoes = imp.colunas.map((c, i) => ({ valor: String(i), rotulo: c }))
  const trocar = (campo: string, v: string) => setMapa(({ [campo]: _antiga, ...resto }) => (v === '' ? resto : { ...resto, [campo]: Number(v) }))
  const grupo = (campos: typeof CAMPOS_EDITAL) => (
    <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
      {campos.map(({ campo, rotulo }) => {
        const col = mapa[campo]
        const exemplo = col === undefined ? '' : imp.amostra.map((l) => l[col]).find(Boolean) ?? ''
        return (
          <div key={campo} className="flex min-w-0 flex-col gap-1.5">
            <Selecao rotulo={rotulo} value={col === undefined ? '' : String(col)} onChange={(v) => trocar(campo, v)} vazio="Não tem na planilha" opcoes={opcoes} disabled={enviando} />
            {exemplo ? <Legenda className="line-clamp-2">Exemplo: {exemplo}</Legenda> : null}
          </div>
        )
      })}
    </div>
  )
  return (
    <Cartao>
      <h2 className="text-lg font-semibold text-primary">Confira as colunas</h2>
      <Legenda>Aba lida: {imp.aba}. {(imp.resumo.lidas ?? 0).toLocaleString('pt-BR')} linhas.</Legenda>
      {imp.abasIgnoradas.length > 0 ? <Aviso tipo="atencao" texto={`Só a primeira aba foi lida. Para importar ${imp.abasIgnoradas.join(', ')}, envie cada uma em um arquivo separado.`} /> : null}
      <h3 className="text-md font-semibold text-secondary">Para achar o edital</h3>
      <Legenda>Basta o link do PNCP, ou o número do edital (ou do processo) junto com o órgão.</Legenda>
      {grupo(CAMPOS_EDITAL)}
      <h3 className="text-md font-semibold text-secondary">Outros dados</h3>
      {grupo(CAMPOS_EXTRAS)}
      {falta ? <Legenda>{falta}</Legenda> : null}
      <div><Botao carregando={enviando} disabled={falta !== null} onClick={() => aoConfirmar(mapa)}>Ver prévia</Botao></div>
    </Cartao>
  )
}
