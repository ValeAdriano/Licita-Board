import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { chamar } from '../../api/cliente'
import { PropostasPncp } from './PropostasPncp'

vi.mock('../../api/cliente', () => ({ chamar: vi.fn() }))
const mock = vi.mocked(chamar)
const prop = (o: object) => ({ id: 'p1', status: 'pendente', tipoEvento: null, dataBase: '2026-12-01', decididoEm: null, eventoId: null, documentoId: 'd1', tipo: 'decisao', subtipo: null, dataAto: '2026-12-02', linkPublico: 'https://pncp.gov.br/x', confianca: 'certa', observacao: null, ...o })

const montar = (podeEditar = true) => render(<MemoryRouter><PropostasPncp empresaId="e1" acompanhamentoId="a1" podeEditar={podeEditar} /></MemoryRouter>)

beforeEach(() => {
  mock.mockReset()
  mock.mockImplementation(async (m: string) => (m === 'GET' ? [prop({}), prop({ id: 'p2', tipo: 'impugnacao', confianca: 'provavel' })] : ({ eventoId: 'ev' } as never)))
})

describe('PropostasPncp', () => {
  it('lista os atos, com selo provável e link com aviso de nova aba', async () => {
    montar()
    expect(await screen.findByText('Decisão administrativa')).toBeInTheDocument()
    expect(screen.getByText('Impugnação')).toBeInTheDocument()
    expect(screen.getAllByText('provável')).toHaveLength(1)
    expect(screen.getAllByText(/abre em nova aba/)).toHaveLength(2)
  })

  it('confirma com o corpo certo', async () => {
    montar()
    fireEvent.click((await screen.findAllByRole('button', { name: 'Lançar prazo' }))[0])
    fireEvent.change(screen.getByLabelText(/Tipo de prazo/), { target: { value: 'razoes_recurso' } })
    fireEvent.change(screen.getByLabelText(/Data e hora/), { target: { value: '2026-12-10T17:00' } })
    fireEvent.change(screen.getByLabelText(/Justificativa/), { target: { value: 'conferido no PNCP' } })
    const botoes = screen.getAllByRole('button', { name: 'Lançar prazo' })
    fireEvent.click(botoes[botoes.length - 1])
    await waitFor(() => expect(mock).toHaveBeenCalledWith('POST', '/empresas/e1/acompanhamentos/a1/propostas-agenda/p1/confirmar', { tipo: 'razoes_recurso', data: '2026-12-10T17:00:00-03:00', justificativa: 'conferido no PNCP' }))
  })

  it('descarta depois da confirmação', async () => {
    montar()
    fireEvent.click((await screen.findAllByRole('button', { name: 'Descartar' }))[0])
    const botoes = await screen.findAllByRole('button', { name: 'Descartar' })
    fireEvent.click(botoes[botoes.length - 1])
    await waitFor(() => expect(mock).toHaveBeenCalledWith('POST', '/empresas/e1/acompanhamentos/a1/propostas-agenda/p1/descartar'))
  })

  it('sem permissão não mostra as ações', async () => {
    montar(false)
    await screen.findByText('Decisão administrativa')
    expect(screen.queryByRole('button', { name: 'Lançar prazo' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Descartar' })).toBeNull()
  })
})
