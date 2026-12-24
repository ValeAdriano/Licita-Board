import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { expect, it, vi } from 'vitest'
import { Requisitos } from './Requisitos'
import type { Dados, Requisito } from './tipos'

const chamar = vi.hoisted(() => vi.fn(async () => ({ status: 'nova' })))
vi.mock('../../api/cliente', () => ({ chamar, ErroApi: class ErroApi extends Error {} }))

const req: Requisito = { id: 'r1', nome: 'Potência', tipo: 'minimo', atributoId: null, operador: '>=', valorNumero: '100.000000000000', valorMax: null, valorTexto: null, unidadeId: null, obrigatorio: true, citacaoEdital: 'potência mínima de 100 cv', pagina: 7, origem: 'manual' }
const dados = { participacao: { id: 'p1' }, requisitos: [req, { ...req, id: 'r2', nome: 'Cor', citacaoEdital: null }], analises: [], produtos: [], atributos: [], unidades: [] } as unknown as Dados

it('sinaliza ao jurídico só requisito com citação, e com motivo', async () => {
  render(<Requisitos empresaId="e1" d={dados} podeEditar aoMudar={() => {}} />)
  expect(screen.getAllByText(/Exige: no mínimo 100$/)[0]).toBeInTheDocument()
  expect(screen.queryByRole('button', { name: 'Sinalizar ao jurídico: Cor' })).toBeNull()
  await userEvent.click(screen.getByRole('button', { name: 'Sinalizar ao jurídico: Potência' }))
  await userEvent.selectOptions(screen.getByRole('combobox', { name: 'O que você viu' }), 'impugnacao')
  expect(screen.getByRole('button', { name: 'Enviar ao jurídico' })).toBeDisabled()
  await userEvent.type(screen.getByRole('textbox', { name: 'Motivo' }), 'Só um fabricante atende')
  await userEvent.click(screen.getByRole('button', { name: 'Enviar ao jurídico' }))
  expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/requisitos/r1/sinalizar', { tipo: 'impugnacao', motivo: 'Só um fabricante atende' })
  expect(await screen.findByText(/Enviado ao jurídico/)).toBeInTheDocument()
})
