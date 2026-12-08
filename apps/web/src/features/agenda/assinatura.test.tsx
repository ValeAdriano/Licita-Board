import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { AssinaturaCalendario } from './AssinaturaCalendario'

const chamar = vi.hoisted(() => vi.fn())
vi.mock('../../api/cliente', async (orig) => ({ ...(await orig<object>()), chamar }))
vi.mock('../acesso/equipe/StepUpModal', () => ({ StepUpModal: () => null }))
const C ='/empresas/e1/calendario/assinatura'

function resp(get: unknown) {
  chamar.mockImplementation((m: string) => Promise.resolve(m === 'GET' ? get : m === 'POST' ? { url: 'https://x/cal.ics?t=abc' } : undefined))
}
async function abrir() {
  const u = userEvent.setup()
  render(<AssinaturaCalendario empresaId="e1" />)
  await u.click(screen.getByRole('button', { name: 'Assinar no calendário' }))
  return u
}

describe('Assinatura do calendário', () => {
  beforeEach(() => chamar.mockReset())

  it('recolhido não chama a API; sem assinatura gera o link, mostra uma vez e copia', async () => {
    resp({ ativa: false })
    const copiar = vi.fn().mockResolvedValue(undefined)
    const u = userEvent.setup()
    Object.defineProperty(navigator, 'clipboard', { value: { writeText: copiar }, configurable: true })
    render(<AssinaturaCalendario empresaId="e1" />)
    expect(chamar).not.toHaveBeenCalled()
    await u.click(screen.getByRole('button', { name: 'Assinar no calendário' }))
    await u.click(await screen.findByRole('button', { name: 'Gerar link' }))
    expect(chamar).toHaveBeenCalledWith('POST', C, { stepUp: null })
    expect((await screen.findByLabelText('Seu link do calendário') as HTMLInputElement).value).toBe('https://x/cal.ics?t=abc')
    expect(screen.getByText(/o link não aparece de novo/)).toBeTruthy()
    await u.click(screen.getByRole('button', { name: 'Copiar' }))
    expect(copiar).toHaveBeenCalledWith('https://x/cal.ics?t=abc')
    expect(await screen.findByText('Copiado')).toBeTruthy()
  })

  it('ativa: mostra datas, rotaciona com confirmação e desativa sem step-up', async () => {
    resp({ ativa: true, criadaEm: '2026-12-01T12:00:00Z', ultimoUsoEm: null })
    const u = await abrir()
    expect(await screen.findByText(/Ativa desde 01\/12\/2026 · último uso nunca/)).toBeTruthy()
    await u.click(screen.getByRole('button', { name: 'Gerar novo link' }))
    expect(screen.getByText(/o antigo parar de funcionar/)).toBeTruthy()
    await u.click(screen.getByRole('button', { name: 'Confirmar novo link' }))
    await waitFor(() => expect(chamar).toHaveBeenCalledWith('POST', C, { stepUp: null }))
    await u.click(screen.getByRole('button', { name: 'Desativar' }))
    await waitFor(() => expect(chamar).toHaveBeenCalledWith('DELETE', C))
  })
})
