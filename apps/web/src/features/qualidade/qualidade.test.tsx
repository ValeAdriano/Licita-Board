import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Qualidade from '../../pages/Qualidade'
import { linkDoAchado, resumo, type Achado } from './achados'
import { QualidadePlataforma } from './QualidadePlataforma'

const mocks = vi.hoisted(() => ({ pode: vi.fn() }))
vi.mock('../acesso/contexto', () => ({ useAcesso: () => ({ empresa: { empresaId: 'e1', empresa: 'Alfa Ltda' }, pode: mocks.pode }) }))

const resposta = (corpo: unknown, status = 200): Response => ({ ok: status < 400, status, json: () => Promise.resolve(corpo) }) as Response
const achados = [
  { id: 'a1', codigo: 'prazo_divergente', gravidade: 'alta', tabela: 'priv.agenda_eventos', registroId: 'x', detalhe: { gravado: '2026-12-10', recalculado: '2026-12-11' }, criadoEm: '2026-12-08T10:00:00Z', resolvidoEm: null, nota: null },
  { id: 'a2', codigo: 'ficha_desatualizada', gravidade: 'media', tabela: 'priv.fichas_tecnicas', registroId: 'y', detalhe: { motivo: 'vencida' }, criadoEm: '2026-12-08T10:00:00Z', resolvidoEm: null, nota: null },
]
const fetchMock = vi.fn()
const montar = (url = '/qualidade') => render(<MemoryRouter initialEntries={[url]}><Qualidade /></MemoryRouter>)

beforeEach(() => {
  mocks.pode.mockReset().mockReturnValue(true)
  fetchMock.mockReset().mockImplementation((_url: string, init?: RequestInit) => Promise.resolve(init?.method === 'POST' ? resposta(null, 204) : resposta(achados)))
  vi.stubGlobal('fetch', fetchMock)
})

describe('Qualidade', () => {
  it('lista com rótulo humano, resumo e link', async () => {
    montar()
    expect(await screen.findByText('Prazo diferente do recálculo')).toBeInTheDocument()
    expect(screen.getByText('Gravado 10/12/2026, recálculo 11/12/2026.')).toBeInTheDocument()
    expect(screen.getByText('Motivo: validade vencida.')).toBeInTheDocument()
    expect(screen.getAllByRole('link', { name: 'Abrir o item' })[1]).toHaveAttribute('href', '/cadastros?aba=produtos')
    expect(String(fetchMock.mock.calls[0]?.[0])).toContain('/empresas/e1/qualidade/achados?abertos=1')
  })

  it('aba resolvidos na URL pede abertos=0', async () => {
    montar('/qualidade?aba=resolvidos')
    await screen.findByText('Prazo diferente do recálculo')
    expect(String(fetchMock.mock.calls[0]?.[0])).toContain('abertos=0')
  })

  it('resolver chama a rota certa com a nota', async () => {
    montar()
    fireEvent.click((await screen.findAllByRole('button', { name: 'Marcar como resolvido' }))[0]!)
    fireEvent.change(await screen.findByLabelText('Nota (opcional)'), { target: { value: 'conferido' } })
    const botoes = screen.getAllByRole('button', { name: 'Marcar como resolvido' })
    fireEvent.click(botoes[botoes.length - 1]!)
    await waitFor(() => expect(fetchMock.mock.calls.some(([u, i]) => String(u).endsWith('/empresas/e1/qualidade/achados/a1/resolver') && i?.method === 'POST' && i.body === JSON.stringify({ nota: 'conferido' }))).toBe(true))
  })

  it('sem relatorios/editar não há botão de resolver', async () => {
    mocks.pode.mockImplementation((_m: string, a: string) => a === 'visualizar')
    montar()
    await screen.findByText('Prazo diferente do recálculo')
    expect(screen.queryByRole('button', { name: 'Marcar como resolvido' })).toBeNull()
  })

  it('sem relatorios/visualizar não chama a API', () => {
    mocks.pode.mockReturnValue(false)
    montar()
    expect(screen.getByText(/não tem permissão/)).toBeInTheDocument()
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('estado vazio amigável', async () => {
    fetchMock.mockImplementation(() => Promise.resolve(resposta([])))
    montar()
    expect(await screen.findByText('Nenhum problema encontrado.')).toBeInTheDocument()
  })
})

describe('linkDoAchado', () => {
  it('documento pendente abre o acompanhamento na aba Documentos; na plataforma, sem link', () => {
    const a = { id: 'd1', codigo: 'documento_pendente', gravidade: 'alta', tabela: 'priv.acompanhamentos', registroId: 'ac9', detalhe: { ausentes: 1, vencidos: 0 }, criadoEm: '2026-12-08T10:00:00Z' } as Achado
    expect(linkDoAchado(a)).toBe('/agenda/acompanhamentos/ac9?aba=documentos')
    expect(linkDoAchado(a, true)).toBeNull()
  })
  it('alerta não enviado: resumo com o marco e link à agenda', () => {
    const a = { id: 'al1', codigo: 'alerta_nao_enviado', gravidade: 'alta', tabela: 'priv.agenda_eventos', registroId: 'ev1', detalhe: { marco: 'D-3' }, criadoEm: '2026-12-08T10:00:00Z' } as Achado
    expect(resumo(a)).toBe('Aviso D-3 do prazo sem registro de envio.')
    expect(linkDoAchado(a)).toBe('/agenda')
  })
})

describe('QualidadePlataforma', () => {
  it('mostra só códigos não zerados e as rodadas', async () => {
    fetchMock.mockImplementation(() => Promise.resolve(resposta({
      porCodigo: [{ codigo: 'job_falhando', total: 2, altas: 0 }, { codigo: 'edital_duplicado', total: 0, altas: 0 }],
      achados: [{ id: 'p1', codigo: 'job_falhando', gravidade: 'media', tabela: 'ops.jobs', registroId: 'coleta', detalhe: { falhas_24h: 3 }, criadoEm: '2026-12-08T10:00:00Z' }],
      rodadas: [{ id: 'r1', iniciadaEm: '2026-12-08T09:00:00Z', concluidaEm: null, erro: 'x', achados: 4, expurgados: 0 }],
    })))
    render(<MemoryRouter><QualidadePlataforma /></MemoryRouter>)
    expect(await screen.findByText(/2 no total/)).toBeInTheDocument()
    expect(screen.queryByText('Edital duplicado')).toBeNull()
    expect(screen.getByText('Com erro')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Marcar como resolvido' }))
    const botoes = await screen.findAllByRole('button', { name: 'Marcar como resolvido' })
    fireEvent.click(botoes[botoes.length - 1]!)
    await waitFor(() => expect(fetchMock.mock.calls.some(([u, i]) => String(u).endsWith('/plataforma/qualidade/achados/p1/resolver') && i?.method === 'POST')).toBe(true))
  })
})
