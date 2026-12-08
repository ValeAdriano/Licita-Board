import { render, screen } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { PorPlataforma } from './PorPlataforma'

const resposta = (corpo: unknown): Response => ({ ok: true, status: 200, json: () => Promise.resolve(corpo) }) as Response
const fetchMock = vi.fn()
beforeEach(() => { fetchMock.mockReset(); vi.stubGlobal('fetch', fetchMock) })

describe('PorPlataforma', () => {
  it('mostra carregando e depois a lista em pt-BR', async () => {
    fetchMock.mockResolvedValue(resposta([{ plataforma: 'ComprasNet', editais: 1234, percentual: 61.5 }, { plataforma: 'BLL', editais: 10, percentual: 0.5 }]))
    render(<PorPlataforma />)
    expect(screen.getByRole('status')).toBeInTheDocument()
    expect(await screen.findByText('ComprasNet')).toBeInTheDocument()
    expect(screen.getByText('1.234')).toBeInTheDocument()
    expect(screen.getByText('61,5%')).toBeInTheDocument()
    expect(screen.getByText('0,5%')).toBeInTheDocument()
  })
  it('mostra o estado vazio', async () => {
    fetchMock.mockResolvedValue(resposta([]))
    render(<PorPlataforma />)
    expect(await screen.findByText('Nenhum edital coletado nos últimos 30 dias.')).toBeInTheDocument()
  })
})
