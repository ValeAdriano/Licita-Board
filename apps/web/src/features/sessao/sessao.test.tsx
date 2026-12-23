import { act, fireEvent, render, screen } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import Sessao from '../../pages/Sessao'
import { mmss, type Painel } from './tipos'

const chamar = vi.hoisted(() => vi.fn())
const acesso = vi.hoisted(() => ({ permissoes: new Set<string>() }))
vi.mock('../../api/cliente', async (orig) => ({ ...(await orig<object>()), chamar }))
vi.mock('../acesso/contexto', () => ({ useAcesso: () => ({ empresa: { empresaId: 'e1' }, pode: (m: string, a: string) => acesso.permissoes.has(`${m}:${a}`) }) }))

const AGORA = Date.parse('2026-12-23T13:00:00Z')
const PAINEL: Painel = {
  id: 'a1', orgao: 'Município de Exemplo', numeroEdital: '12/2026', portal: null, linkDisputa: 'https://portal.exemplo/1', dataAbertura: '2026-12-23T12:00:00Z', aberturaConfirmada: true,
  agora: '2026-12-23T13:00:00Z', aberta: true, prazos: [{ id: 'm1', participacaoId: null, abertoEm: '2026-12-23T13:00:00Z', duracaoMin: 10, fim: '2026-12-23T13:10:00Z' }],
  evento: { id: 'ev', status: 'sugerido', regraValidada: false }, itens: [{ participacaoId: 'p1', numeroItem: 1, item: 'Veículo' }], motivos: null, pisos: null,
  marcos: [{ id: 'm1', marco: 'prazo_intencao_aberto', ocorridoEm: '2026-12-23T13:00:00Z', duracaoMin: 10, fim: '2026-12-23T13:10:00Z', participacaoId: null, classificacao: null, arrematanteCnpj: null, arrematanteNome: null, observacao: null, quem: 'Ana', corrigido: false, recente: true }],
}
let painel: Painel
const posts = () => chamar.mock.calls.filter(([m]) => m === 'POST')
async function abrir() {
  render(<MemoryRouter initialEntries={['/s/a1']}><Routes><Route path="/s/:id" element={<Sessao />} /></Routes></MemoryRouter>)
  await act(() => vi.advanceTimersByTimeAsync(0))
}
const clicar = async (nome: string | RegExp) => { fireEvent.click(screen.getByRole('button', { name: nome })); await act(() => vi.advanceTimersByTimeAsync(0)) }

describe('modo sessão', () => {
  beforeEach(() => {
    // o aparelho está 3 horas adiantado: a contagem tem de seguir o servidor
    vi.useFakeTimers({ now: AGORA + 3 * 3_600_000 })
    painel = PAINEL
    acesso.permissoes = new Set(['agenda:visualizar', 'agenda:editar'])
    chamar.mockReset().mockImplementation((m: string) => Promise.resolve(m === 'GET' ? painel : { id: 'x' }))
  })
  afterEach(() => { vi.useRealTimers() })

  it('conta pelo relógio do servidor, avisa no último minuto e quando termina', async () => {
    await abrir()
    expect(screen.getByRole('timer').textContent).toBe('10:00')
    chamar.mockRejectedValue(new Error('sem rede')) // releituras falham: a contagem continua e a tela avisa
    await act(() => vi.advanceTimersByTimeAsync(9 * 60_000 + 30_000))
    expect(screen.getByRole('timer').textContent).toBe('00:30')
    expect(screen.getByText(/a tela pode estar desatualizada/)).toBeTruthy()
    await act(() => vi.advanceTimersByTimeAsync(40_000))
    expect(screen.getByRole('timer').textContent).toBe('00:00')
    expect(screen.getByText(/terminou às 10:10 sem manifestação/)).toBeTruthy()
  })

  it('a releitura automática vai em fundo: não segura a sessão aberta', async () => {
    await abrir()
    await act(() => vi.advanceTimersByTimeAsync(15_000))
    expect(chamar.mock.calls[0]).toEqual(['GET', '/empresas/e1/acompanhamentos/a1/sessao'])
    expect(chamar.mock.calls[1]).toEqual(['GET', '/empresas/e1/acompanhamentos/a1/sessao', undefined, { fundo: true }])
  })

  it('se a releitura depois de registrar falha, a contagem continua; acesso negado limpa a tela', async () => {
    await abrir()
    chamar.mockImplementation((m: string) => (m === 'GET' ? Promise.reject(new Error('sem rede')) : Promise.resolve({ id: 'x' })))
    await clicar('Lances encerrados')
    expect(posts()).toHaveLength(1)
    expect(screen.getByRole('timer').textContent).toBe('10:00')
    chamar.mockRejectedValue(Object.assign(new Error('Não encontrado.'), { status: 404 }))
    await act(() => vi.advanceTimersByTimeAsync(15_000))
    expect(screen.queryByRole('timer')).toBeNull()
  })

  it('dois prazos: uma contagem para cada, e a decisão diz qual', async () => {
    painel = { ...PAINEL, prazos: [{ id: 'm2', participacaoId: 'p1', abertoEm: '2026-12-23T13:00:00Z', duracaoMin: 5, fim: '2026-12-23T13:05:00Z' }, ...PAINEL.prazos] }
    await abrir()
    expect(screen.getAllByRole('timer').map((x) => x.textContent)).toEqual(['05:00', '10:00'])
    await clicar('Já manifestei a intenção no portal')
    expect(screen.getByRole<HTMLButtonElement>('button', { name: 'Registrar' }).disabled).toBe(true)
    expect(screen.getAllByText('De qual prazo?').length).toBeGreaterThan(0)
  })

  it('prazo vencido ainda aceita a decisão; decidido não mostra contagem', async () => {
    painel = { ...PAINEL, evento: { id: 'ev', status: 'prazo_perdido', regraValidada: false } }
    await abrir()
    expect(screen.getByRole('button', { name: 'Já manifestei a intenção no portal' })).toBeTruthy()
    painel = { ...PAINEL, prazos: [], evento: { id: 'ev', status: 'protocolado', regraValidada: false } }
    await act(() => vi.advanceTimersByTimeAsync(15_000))
    expect(screen.queryByRole('timer')).toBeNull()
    expect(screen.getByText('Intenção de recurso manifestada no portal.')).toBeTruthy()
  })

  it('prazo aberto pede a duração; marco simples é um toque; manifestar pede confirmação', async () => {
    await abrir()
    await clicar('Lances encerrados')
    expect(posts()[0]).toEqual(['POST', '/empresas/e1/acompanhamentos/a1/sessao/marcos', { marco: 'lances_encerrados' }])
    await clicar('O pregoeiro abriu o prazo de intenção')
    fireEvent.change(screen.getByRole('textbox', { name: /Duração/ }), { target: { value: '20' } })
    await clicar('Registrar e avisar o jurídico')
    expect(posts()[1]).toEqual(['POST', '/empresas/e1/acompanhamentos/a1/sessao/marcos', { marco: 'prazo_intencao_aberto', duracaoMin: 20, participacaoId: null }])
    await clicar('Já manifestei a intenção no portal')
    expect(posts()).toHaveLength(2)
    expect(screen.getByText(/O sistema não envia nada/)).toBeTruthy()
    await clicar('Registrar')
    expect(posts()[2]?.[2]).toEqual({ marco: 'intencao_manifestada', prazoId: 'm1' })
  })

  it('corrigir só a duração mantém a hora exata do marco', async () => {
    painel = { ...PAINEL, marcos: [{ ...(PAINEL.marcos[0] as Painel['marcos'][number]), ocorridoEm: '2026-12-23T13:00:42Z' }] }
    await abrir()
    await clicar(/^Corrigir Prazo de intenção/)
    fireEvent.change(screen.getByRole('textbox', { name: /Duração/ }), { target: { value: '30' } })
    await clicar('Salvar correção')
    expect(posts()[0]).toEqual(['POST', '/empresas/e1/sessao/marcos/m1/corrigir', { ocorridoEm: '2026-12-23T13:00:42Z', observacao: null, duracaoMin: 30, participacaoId: null }])
  })

  it('jurídico que não edita a agenda decide não recorrer com justificativa', async () => {
    acesso.permissoes = new Set(['agenda:visualizar', 'juridico:elaborar_peca'])
    painel = { ...PAINEL, motivos: [{ participacaoId: 'p1', recomendacao: 'recorrer', justificativa: null, achados: [{ descricao: 'Certidão vencida', classificacao: 'forte', prova: 'página 3', citacao: null }] }] }
    await abrir()
    expect(screen.queryByRole('button', { name: 'Lances encerrados' })).toBeNull()
    expect(screen.getByText('Certidão vencida')).toBeTruthy()
    await clicar('Não vamos recorrer')
    expect(screen.getByRole<HTMLButtonElement>('button', { name: 'Registrar decisão' }).disabled).toBe(true)
    fireEvent.change(screen.getByRole('textbox', { name: /Justificativa/ }), { target: { value: 'sem chance de reverter' } })
    await clicar('Registrar decisão')
    expect(posts()[0]).toEqual(['POST', '/empresas/e1/acompanhamentos/a1/sessao/nao-recorrer', { justificativa: 'sem chance de reverter', prazoId: 'm1' }])
  })

  it('só leitura não vê botões; o piso some quando a conexão cai', async () => {
    acesso.permissoes = new Set(['agenda:visualizar'])
    painel = { ...PAINEL, pisos: [{ participacaoId: 'p1', piso: '105.500000', pisoTotal: '1055.0000', base: 'unitario' }] }
    await abrir()
    expect(screen.queryByText('O que aconteceu agora?')).toBeNull()
    expect(screen.getByText('R$ 105,50 por unidade')).toBeTruthy()
    chamar.mockRejectedValue(new Error('sem rede'))
    await act(() => vi.advanceTimersByTimeAsync(15_000))
    expect(screen.queryByText('R$ 105,50 por unidade')).toBeNull()
  })

  it('formata minutos, horas e nunca fica negativo', () => {
    expect([mmss(61_000), mmss(3_600_000), mmss(-5)]).toEqual(['01:01', '1:00:00', '00:00'])
  })
})
