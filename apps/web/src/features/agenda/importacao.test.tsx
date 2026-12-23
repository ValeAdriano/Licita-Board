import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import ImportarAgenda from '../../pages/ImportarAgenda'
import { faltaNoMapeamento, type Importacao, type LinhaPlanilha } from './importacao'

const chamar = vi.hoisted(() => vi.fn())
const acesso = vi.hoisted(() => ({ permissoes: new Set<string>() }))
vi.mock('../../api/cliente', async (orig) => ({ ...(await orig<object>()), chamar }))
vi.mock('../acesso/contexto', () => ({ useAcesso: () => ({ empresa: { empresaId: 'e1', empresa: 'Empresa Teste' }, pode: (m: string, a: string) => acesso.permissoes.has(`${m}:${a}`) }) }))
const BASE = '/empresas/e1/agenda/importacoes'

const IMP: Importacao = {
  id: 'i1', status: 'lida', erro: null, aba: 'Agenda', abasIgnoradas: ['2025'], colunas: ['Órgão', 'Edital', 'Cor'], mapeamento: { orgao: 0 },
  resumo: { lidas: 3 }, criadaEm: '2026-12-20T12:00:00Z', amostra: [['Município X', '12/2026', 'azul']],
}
const LINHA: LinhaPlanilha = { linha: 4, resultado: 'inconsistente', motivos: ['edital não encontrado no sistema'], dados: ['Município X', '12/2026', 'azul'], editalId: null, numeroEdital: null, objeto: null, acompanhamentoId: null }

function api(imp: Importacao, linhas: Partial<Record<string, LinhaPlanilha[]>> = {}, depois?: Importacao) {
  let atual = imp
  chamar.mockImplementation((metodo: string, caminho: string) => {
    if (metodo === 'POST') { atual = depois ?? atual; return Promise.resolve({}) }
    if (caminho.includes('/linhas?')) return Promise.resolve(linhas[new URLSearchParams(caminho.split('?')[1]).get('resultado') ?? ''] ?? [])
    return Promise.resolve(caminho === BASE ? [{ id: 'i1', status: 'confirmada', erro: null, resumo: { lidas: 3, importadas: 1 }, criadaEm: IMP.criadaEm }] : atual)
  })
}
const abrir = (url = '/agenda/importar?id=i1') => { render(<MemoryRouter initialEntries={[url]}><ImportarAgenda /></MemoryRouter>); return userEvent.setup() }

describe('importar planilha da agenda', () => {
  beforeEach(() => { chamar.mockReset(); acesso.permissoes = new Set(['agenda:cadastrar', 'editais:cadastrar']) })

  it('diz o que falta no mapeamento para achar o edital', () => {
    expect(faltaNoMapeamento({ link_pncp: 0 })).toBeNull()
    expect(faltaNoMapeamento({ numero_edital: 0, orgao: 1 })).toBeNull()
    expect(faltaNoMapeamento({ processo: 0, cnpj_orgao: 1 })).toBeNull()
    expect(faltaNoMapeamento({ numero_edital: 0 })).toMatch(/órgão/)
    expect(faltaNoMapeamento({ orgao: 0 })).toMatch(/número do edital/)
    expect(faltaNoMapeamento({ link_pncp: 1, item: 1 })).toMatch(/dois campos/)
  })

  it('sem permissão não mostra o envio nem chama a API', () => {
    acesso.permissoes = new Set(['agenda:visualizar'])
    abrir('/agenda/importar')
    expect(screen.getByText(/não tem permissão para importar/)).toBeTruthy()
    expect(chamar).not.toHaveBeenCalled()
  })

  it('confere as colunas com exemplo, avisa das abas ignoradas e pede a prévia', async () => {
    api(IMP, {}, { ...IMP, status: 'calculando' })
    const u = abrir()
    expect(await screen.findByText(/2025, envie cada uma/)).toBeTruthy()
    expect(screen.getByText('Exemplo: Município X')).toBeTruthy()
    const ver = screen.getByRole('button', { name: 'Ver prévia' }) as HTMLButtonElement
    expect(ver.disabled).toBe(true)
    await u.selectOptions(screen.getByRole('combobox', { name: 'Número do edital' }), '1')
    expect(screen.getByText('Exemplo: 12/2026')).toBeTruthy()
    await u.click(ver)
    expect(chamar).toHaveBeenCalledWith('POST', `${BASE}/i1/mapeamento`, { mapeamento: { orgao: 0, numero_edital: 1 } })
    expect(await screen.findByText(/montando a prévia/)).toBeTruthy()
  })

  it('mostra a prévia com os motivos e só importa quando a pessoa confirma', async () => {
    const previa: Importacao = { ...IMP, status: 'previa', mapeamento: { orgao: 0, numero_edital: 1 }, resumo: { lidas: 3, novas: 1, duplicadas: 0, inconsistentes: 1 } }
    api(previa, { nova: [{ ...LINHA, linha: 2, resultado: 'nova', motivos: [], editalId: 'ed1', numeroEdital: '12/2026', objeto: 'Aquisição' }], inconsistente: [LINHA] },
      { ...previa, status: 'confirmada', resumo: { lidas: 3, importadas: 1, duplicadas: 0, inconsistentes: 1 } })
    const u = abrir()
    expect((await screen.findByRole('link', { name: 'Edital 12/2026' })).getAttribute('href')).toBe('/editais/ed1')
    await u.click(screen.getByRole('tab', { name: 'Inconsistentes (1)' }))
    const item = (await screen.findByText(/Edital não encontrado no sistema/)).closest('li')
    expect(within(item as HTMLElement).getByText('Linha 4')).toBeTruthy()
    expect(screen.getByRole('link', { name: 'Importar edital que falta' })).toBeTruthy()
    expect(chamar.mock.calls.some(([m]) => m === 'POST')).toBe(false)
    await u.click(screen.getByRole('button', { name: 'Importar 1 linha' }))
    expect(chamar).toHaveBeenCalledWith('POST', `${BASE}/i1/confirmar`, { mapeamento: { orgao: 0, numero_edital: 1 } })
    expect(await screen.findByText(/1 linha importada para a agenda/)).toBeTruthy()
  })

  it('planilha recusada mostra o motivo; a lista de recentes reabre uma importação', async () => {
    api({ ...IMP, status: 'falhou', erro: 'planilha com macro não é aceita' })
    const u = abrir()
    expect(await screen.findByText(/planilha com macro não é aceita/)).toBeTruthy()
    await u.click(screen.getByRole('button', { name: 'Enviar outra planilha' }))
    await u.click(await screen.findByRole('link', { name: /Planilha de 20\/12\/2026/ }))
    await waitFor(() => expect(screen.getByText(/planilha com macro/)).toBeTruthy())
  })
})
