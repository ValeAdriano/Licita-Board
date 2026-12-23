import { render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, expect, it, vi } from 'vitest'
import { chamar } from '../../api/cliente'
import { ConferenciaConcorrente, type ExigenciaConcorrente, type NumeroConcorrente } from './ConferenciaConcorrente'

vi.mock('../../api/cliente', () => ({ chamar: vi.fn(async () => ({ id: 'novo' })), ErroApi: class ErroApi extends Error {} }))

const nova: ExigenciaConcorrente = { exigenciaId: 'e1', nome: 'CND federal', pasta: 'fiscal_trabalhista', conferenciaId: null, apresentado: null, validade: null, semVencimento: null, prova: null, situacao: null, sessao: null, aviso: null }
const vencida: ExigenciaConcorrente = { ...nova, exigenciaId: 'e2', nome: 'CNDT', conferenciaId: 'c2', apresentado: true, validade: '2026-12-09', semVencimento: false, prova: 'Habilitação, p. 14', situacao: 'vencido', sessao: '2026-12-10', aviso: 'ME/EPP: a confirmar' }
const indice: NumeroConcorrente = { id: 'n1', rotulo: 'Endividamento', numerador: '60', denominador: '100', sentido: 'maximo', limite: '0.5', apurado: '0.6000', prova: null, situacao: 'nao_atende' }

const recarregar = vi.fn()
const abrir = (editar = true) => render(<ConferenciaConcorrente base="/b" parecerId="p1" exigencias={[nova, vencida]} numeros={[indice]} editar={editar} recarregar={recarregar} />)
const item = (nome: string) => within(screen.getByRole('listitem', { name: nome }))
beforeEach(() => vi.clearAllMocks())

it('enquanto o servidor calcula dá para atualizar, e patrimônio negativo é aceito', async () => {
  render(<ConferenciaConcorrente base="/b" parecerId="p1" exigencias={[]} numeros={[{ ...indice, situacao: null }]} editar recarregar={recarregar} />)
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
