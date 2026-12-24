import { render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, expect, it, vi } from 'vitest'
import { chamar } from '../../api/cliente'
import type { RequisitoConcorrente } from './ProdutoConcorrente'
import { ConferenciaConcorrente, type ExigenciaConcorrente, type NumeroConcorrente } from './ConferenciaConcorrente'

vi.mock('../../api/cliente', () => ({ chamar: vi.fn(async () => ({ id: 'novo' })), ErroApi: class ErroApi extends Error {} }))

const nova: ExigenciaConcorrente = { exigenciaId: 'e1', nome: 'CND federal', pasta: 'fiscal_trabalhista', conferenciaId: null, apresentado: null, validade: null, semVencimento: null, prova: null, situacao: null, sessao: null, aviso: null }
const vencida: ExigenciaConcorrente = { ...nova, exigenciaId: 'e2', nome: 'CNDT', conferenciaId: 'c2', apresentado: true, validade: '2026-12-09', semVencimento: false, prova: 'Habilitação, p. 14', situacao: 'vencido', sessao: '2026-12-10', aviso: 'ME/EPP: a confirmar' }
const indice: NumeroConcorrente = { id: 'n1', rotulo: 'Endividamento', numerador: '60', denominador: '100', sentido: 'maximo', limite: '0.5', apurado: '0.6000', prova: null, situacao: 'nao_atende' }

const UNIDADES = [{ id: 'kg', simbolo: 'kg', grandeza: 'massa' }, { id: 't', simbolo: 't', grandeza: 'massa' }, { id: 'm', simbolo: 'm', grandeza: 'comprimento' }]
const carga: RequisitoConcorrente = {
  requisitoId: 'r1', nome: 'Carga útil', operador: '>=', valorNumero: '1500.000000000000', valorMax: null, valorTexto: null, unidadeId: 'kg', obrigatorio: true, citacaoEdital: 'carga útil mínima de 1.500 kg', pagina: 7,
  conferenciaId: 'k1', numero: '1200.5', texto: null, sim: null, ofertaUnidadeId: 'kg', prova: 'Ficha, p. 2', situacao: 'nao_atende', aviso: null,
}
const vidro: RequisitoConcorrente = { ...carga, requisitoId: 'r2', nome: 'Vidro elétrico', operador: 'sim', valorNumero: null, unidadeId: null, conferenciaId: null, numero: null, ofertaUnidadeId: null, prova: null, situacao: null }
const recarregar = vi.fn()
const abrir = (editar = true) => render(<ConferenciaConcorrente base="/b" parecerId="p1" exigencias={[nova, vencida]} numeros={[indice]} requisitos={[carga, vidro]} unidades={UNIDADES} editar={editar} recarregar={recarregar} />)
const item = (nome: string) => within(screen.getByRole('listitem', { name: nome }))
beforeEach(() => vi.clearAllMocks())

it('enquanto o servidor calcula dá para atualizar, e patrimônio negativo é aceito', async () => {
  render(<ConferenciaConcorrente base="/b" parecerId="p1" exigencias={[]} numeros={[{ ...indice, situacao: null }]} requisitos={[]} unidades={[]} editar recarregar={recarregar} />)
  await userEvent.click(screen.getByRole('button', { name: 'Atualizar' }))
  expect(recarregar).toHaveBeenCalled()
  await userEvent.click(screen.getByRole('button', { name: 'Alterar: Endividamento' }))
  const valor = screen.getByRole('textbox', { name: 'Valor da concorrente' })
  await userEvent.clear(valor)
  await userEvent.type(valor, '-1.500,50')
  await userEvent.click(screen.getByRole('button', { name: 'Salvar número' }))
  expect(chamar).toHaveBeenCalledWith('PUT', '/b/p1/numeros/n1', { rotulo: 'Endividamento', numerador: '-1500.50', denominador: '100', sentido: 'maximo', limite: '0.5', prova: null })
})

it('o que não foi conferido não aparece como falta, e a falha vira achado sem classificação', async () => {
  abrir()
  item('CND federal').getByText('Não conferido')
  expect(item('CND federal').queryByRole('button', { name: /Criar achado/ })).toBeNull()
  item('CNDT').getByText('ME/EPP: a confirmar')
  await userEvent.click(item('CNDT').getByRole('button', { name: /Criar achado/ }))
  expect(chamar).toHaveBeenCalledWith('POST', '/b/p1/achados', { tipo: 'certidao', descricao: 'CNDT: vencido na data da sessão (validade 09/12/2026, sessão 10/12/2026)', prova: 'Habilitação, p. 14' })
})

it('documento não apresentado vai sem validade', async () => {
  abrir()
  await userEvent.click(item('CND federal').getByRole('button', { name: /Conferir/ }))
  expect(screen.getByRole('button', { name: 'Salvar conferência' })).toBeDisabled()
  await userEvent.selectOptions(screen.getByRole('combobox', { name: 'A concorrente apresentou?' }), 'nao')
  await userEvent.click(screen.getByRole('button', { name: 'Salvar conferência' }))
  expect(chamar).toHaveBeenCalledWith('PUT', '/b/p1/exigencias/e1', { apresentado: false, validade: null, semVencimento: false, prova: null })
})

it('número digitado em pt-BR vai como texto decimal; valor ambíguo não passa', async () => {
  abrir()
  item('Endividamento').getByText(/60 ÷ 100 = 0,6 · máximo do edital: 0,5/)
  await userEvent.click(screen.getByRole('button', { name: 'Comparar um número' }))
  await userEvent.type(screen.getByRole('textbox', { name: 'O que está sendo comparado' }), 'Patrimônio líquido')
  await userEvent.type(screen.getByRole('textbox', { name: 'Valor da concorrente' }), '1.500')
  await userEvent.type(screen.getByRole('textbox', { name: 'Limite do edital' }), '2.000,50')
  expect(screen.getByRole('button', { name: 'Salvar número' })).toBeDisabled()
  await userEvent.type(screen.getByRole('textbox', { name: 'Valor da concorrente' }), ',00')
  await userEvent.click(screen.getByRole('button', { name: 'Salvar número' }))
  expect(chamar).toHaveBeenCalledWith('POST', '/b/p1/numeros', { rotulo: 'Patrimônio líquido', numerador: '1500.00', denominador: '1', sentido: 'minimo', limite: '2000.50', prova: null })
})

it('quem só visualiza não altera nada', () => {
  abrir(false)
  item('CNDT').getByText('Vencido na sessão')
  expect(screen.queryAllByRole('button')).toEqual([])
})

it('produto dela: a falha vira achado com a citação do edital e a prova', async () => {
  abrir()
  item('Carga útil').getByText(/Edital exige: no mínimo 1500 kg · ela oferece:/)
  await userEvent.click(item('Carga útil').getByRole('button', { name: /Criar achado/ }))
  expect(chamar).toHaveBeenCalledWith('POST', '/b/p1/achados', { tipo: 'produto_tecnico', descricao: 'Carga útil: a concorrente oferece 1200,5 kg; o edital exige no mínimo 1500 kg', prova: 'Ficha, p. 2', citacaoEdital: 'carga útil mínima de 1.500 kg' })
  item('Vidro elétrico').getByText('Não conferido')
  expect(item('Vidro elétrico').queryByRole('button', { name: /Criar achado/ })).toBeNull()
})

it('produto dela: valor com a unidade da mesma grandeza e só com a prova', async () => {
  abrir()
  await userEvent.click(item('Carga útil').getByRole('button', { name: /Alterar/ }))
  const form = item('Carga útil')
  expect(within(form.getByRole('combobox', { name: 'Unidade' })).getAllByRole('option').map((o) => o.textContent)).toEqual(['kg', 't'])
  await userEvent.selectOptions(form.getByRole('combobox', { name: 'Unidade' }), 't')
  await userEvent.clear(form.getByRole('textbox', { name: 'Valor oferecido por ela' }))
  await userEvent.type(form.getByRole('textbox', { name: 'Valor oferecido por ela' }), '1,2')
  const prova = form.getByRole('textbox', { name: /Onde está/ })
  await userEvent.clear(prova)
  expect(form.getByRole('button', { name: 'Salvar conferência' })).toBeDisabled()
  await userEvent.type(prova, 'Ficha, p. 3')
  await userEvent.click(form.getByRole('button', { name: 'Salvar conferência' }))
  expect(chamar).toHaveBeenCalledWith('PUT', '/b/p1/requisitos/r1', { numero: '1.2', texto: null, sim: null, unidadeId: 't', prova: 'Ficha, p. 3' })
})
