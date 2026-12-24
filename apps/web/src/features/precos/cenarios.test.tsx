import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter, Route, Routes } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Preco from '../../pages/Preco'
import type { Cenario } from './Cenarios'

const chamar = vi.hoisted(() => vi.fn())
const acesso = vi.hoisted(() => ({ permissoes: new Set<string>() }))
vi.mock('../../api/cliente', async (orig) => ({ ...(await orig<object>()), chamar }))
vi.mock('../acesso/contexto', () => ({ useAcesso: () => ({ empresa: { empresaId: 'e1', empresa: 'Empresa Teste' }, pode: (m: string, a: string) => acesso.permissoes.has(`${m}:${a}`) }) }))
vi.mock('../acesso/equipe/StepUpModal', () => ({ StepUpModal: () => null }))

const PREC = {
  id: 'p1', quantidade: '10.0000', valorEstimadoUnit: '200.0000', margemDesejada: '20.0000', margemMinima: '10.0000', casas: 2, arredondamento: 'half_up', precoProposto: null, limiteInexequivel: null,
  meEpp: true, modalidade: null, percentualEmpate: '5.0000', baseDisputa: 'unitario', cenariosForaDeOrdem: false, custoDiretoUnit: '100.000000', percentuaisSobrePreco: '0.0000', precoMinimoUnit: '111.120000',
  precoOfertaUnit: '125.000000', precoFinalUnit: '125.000000', totalProposta: '1250.0000', margemBruta: '20.0000', margemLiquida: '20.0000', diferencaEstimado: '-37.5000', abaixoDoMinimo: false,
  riscoInexequivel: 'OK', erroCalculo: null, calculadoEm: '2026-12-20T12:00:00Z', justificativaAbaixo: null, aprovadoEm: null, aprovadoPor: null,
}
const CEN: Cenario = {
  id: 'c1', tipo: 'minimo_autorizado', precoInformado: '105.000000', origem: 'manual', observacao: null, melhorOferta: '100.000000', precoUnit: '105.000000', total: '1050.0000', margemBruta: '4.7619', margemLiquida: '4.7619',
  diferencaEstimado: '-47.5000', abaixoDoMinimo: true, abaixoDoAutorizado: null, riscoInexequivel: 'OK', empateFicto: 'com_direito', empateLimite: '105.000000', cobreMelhorOferta: false, erroCalculo: null,
  calculadoEm: '2026-12-20T12:00:00Z', aprovadoEm: null, aprovadoPor: null, justificativaAbaixo: null, aprovacaoDerrubada: true,
}
function api(cenarios: Cenario[], extra: object = {}, prec: object = {}) {
  chamar.mockImplementation((m: string, c: string) => Promise.resolve(m === 'GET' && c.endsWith('/preco')
    ? { precificacao: { ...PREC, ...prec }, item: { numeroItem: 1, descricao: 'Veículo', quantidade: '10', unidadeMedida: 'UN', valorUnitarioEstimado: '200' }, linhas: [], produtos: [], cenarios, valorFinalResultado: null, ...extra }
    : c.endsWith('/piso-autorizado') ? { piso: '105.500000', pisoTotal: '1055.0000', base: 'total', aprovadoEm: '2026-12-20T12:00:00Z' } : {}))
}
const abrir = () => { render(<MemoryRouter initialEntries={['/x/part1']}><Routes><Route path="/x/:id" element={<Preco />} /></Routes></MemoryRouter>); return userEvent.setup() }

describe('cenários de preço', () => {
  beforeEach(() => { chamar.mockReset(); acesso.permissoes = new Set(['precos:visualizar', 'precos:ver_custos_margens', 'precos:editar', 'precos:aprovar']) })

  it('mostra os números do cenário, o empate como parâmetro não validado e a aprovação derrubada', async () => {
    api([CEN], {}, { cenariosForaDeOrdem: true })
    abrir()
    expect(await screen.findByText('R$ 1.050,00')).toBeTruthy()
    expect(screen.getByText(/há empate ficto.*até R\$ 105,00 por unidade \(5%, ⚖️ não validado/)).toBeTruthy()
    expect(screen.getByText(/Aprovação derrubada/)).toBeTruthy()
    expect(screen.getByText(/fora da ordem esperada/)).toBeTruthy()
    expect(screen.getAllByText('Ainda não informado.')).toHaveLength(3)
  })

  it('abaixo da margem mínima só aprova com justificativa', async () => {
    api([CEN])
    const u = abrir()
    const botao = await screen.findByRole('button', { name: 'Aprovar mínimo autorizado' }) as HTMLButtonElement
    expect(botao.disabled).toBe(true)
    await u.type(screen.getByRole('textbox', { name: /Justificativa \(obrigatória: abaixo da margem/ }), 'Cliente estratégico')
    await u.click(botao)
    expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/cenarios-preco/c1/aprovar', { precoUnit: '105.000000', justificativa: 'Cliente estratégico', stepUp: null })
  })

  it('preço vai como texto decimal; número antigo não aparece enquanto recalcula', async () => {
    api([{ ...CEN, tipo: 'alvo', calculadoEm: null }], {}, { calculadoEm: null })
    const u = abrir()
    expect(await screen.findByText(/R\$ 105,00 por unidade. Calculando…/)).toBeTruthy()
    expect(screen.queryByText('R$ 1.250,00')).toBeNull()
    await u.click(screen.getByRole('button', { name: 'Mudar preço-alvo' }))
    const campo = screen.getByRole('textbox', { name: /Preço-alvo por unidade/ })
    await u.clear(campo)
    await u.type(campo, '1.234,567891')
    await u.click(screen.getByRole('button', { name: 'Salvar' }))
    expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/precificacoes/p1/cenarios', { tipo: 'alvo', precoUnit: '1234.567891', melhorOferta: '100', observacao: null })
  })

  it('pós-negociação usa o valor do resultado só quando a pessoa pede', async () => {
    api([], { valorFinalResultado: '104.0000' })
    const u = abrir()
    await u.click(await screen.findByRole('button', { name: 'Informar após a negociação' }))
    expect(chamar.mock.calls.some(([m]) => m === 'POST')).toBe(false)
    await u.click(screen.getByRole('button', { name: 'Usar o valor final registrado' }))
    await waitFor(() => expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/precificacoes/p1/cenarios', { tipo: 'pos_negociacao', melhorOferta: null, observacao: null, origem: 'resultado' }))
  })

  it('preço negociado abaixo do piso autorizado só é aprovado com justificativa', async () => {
    api([{ ...CEN, id: 'c4', tipo: 'pos_negociacao', abaixoDoMinimo: false, abaixoDoAutorizado: true, aprovacaoDerrubada: false }])
    const u = abrir()
    const botao = await screen.findByRole('button', { name: 'Aprovar preço negociado' }) as HTMLButtonElement
    expect(botao.disabled).toBe(true)
    await u.type(screen.getByRole('textbox', { name: /Justificativa \(obrigatória: abaixo do mínimo autorizado/ }), 'Contrato estratégico')
    await u.click(botao)
    expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/cenarios-preco/c4/aprovar', { precoUnit: '105.000000', justificativa: 'Contrato estratégico', stepUp: null })
  })

  it('quem não vê custos vê só o piso aprovado', async () => {
    acesso.permissoes = new Set(['precos:visualizar'])
    api([CEN])
    abrir()
    expect(await screen.findByText(/R\$ 105,50/)).toBeTruthy()
    expect(screen.getByText(/R\$ 1\.055,00 no total \(a disputa é pelo total\)/)).toBeTruthy()
    expect(chamar.mock.calls.map(([, c]) => c as string)).toEqual(['/empresas/e1/participacoes/part1/piso-autorizado'])
  })
})
