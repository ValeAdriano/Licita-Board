import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { expect, it, vi } from 'vitest'
import { Historico } from './Historico'

const chamar = vi.hoisted(() => vi.fn(() => Promise.resolve([])))
vi.mock('../../api/cliente', async (orig) => ({ ...(await orig<object>()), chamar }))

it('filtra por portal e faixa de valor, sem enviar valor que deixa dúvida', async () => {
  render(<MemoryRouter><Historico empresaId="e1" /></MemoryRouter>)
  fireEvent.change(screen.getByLabelText('Portal'), { target: { value: 'BLL' } })
  fireEvent.change(screen.getByLabelText('Nosso valor final, de (R$)'), { target: { value: '1.500,50' } })
  fireEvent.change(screen.getByLabelText('Nosso valor final, até (R$)'), { target: { value: '2.000' } }) // dois mil ou dois?
  await waitFor(() => expect(chamar).toHaveBeenLastCalledWith('GET', '/empresas/e1/resultados?portal=BLL&valorMin=1500.50'))
})
