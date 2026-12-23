import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { type ItemAmostra, lerLinhas, percentual, ultimosMeses } from '../features/pesquisa/amostra'
import AmostraCobertura from './AmostraCobertura'

const acesso = vi.hoisted(() => ({ superadmin: true }))
vi.mock('../features/acesso/contexto', () => ({ useAcesso: () => ({ usuario: { superadmin: acesso.superadmin } }) }))
const chamar = vi.hoisted(() => vi.fn())
vi.mock('../api/cliente', async (original) => ({ ...(await original<typeof import('../api/cliente')>()), chamar }))

const item = (id: string, extra: Partial<ItemAmostra>): ItemAmostra => ({
  id, referencia: `ref-${id}`, uf: 'PR', orgaoNome: null, dataPublicacao: null, resultadoId: `r-${id}`, encontrado: true, apuradoEm: '2026-12-01T09:00:00Z', editalId: null, causa: null, causaDetalhe: null, ...extra,
})
const abrir = () => render(<MemoryRouter><AmostraCobertura /></MemoryRouter>)
beforeEach(() => { chamar.mockReset(); acesso.superadmin = true })

describe('amostra de cobertura', () => {
  it('sem amostra diz "não medida" e não mostra percentual', async () => {
    chamar.mockResolvedValue({ meses: [], mes: null, itens: [] })
    abrir()
    expect(await screen.findByText(/Não medida: ainda não há editais/)).toBeInTheDocument()
    expect(screen.queryByText(/\d%$/)).toBeNull()
  })
  it('mede só o que foi apurado, lista o que falta e grava a causa', async () => {
    chamar.mockResolvedValue({ meses: ['2026-11-01'], mes: '2026-11-01', itens: [item('1', {}), item('2', { encontrado: false, orgaoNome: 'Prefeitura X' }), item('3', { encontrado: null, resultadoId: null, apuradoEm: null })] })
    abrir()
    expect(await screen.findByText('50%')).toBeInTheDocument()
    expect(screen.getByText('1 de 2 encontrados')).toBeInTheDocument()
    expect(screen.getByText('Abaixo da meta')).toBeInTheDocument()
    expect(screen.getByText(/1 ainda sem apuração/)).toBeInTheDocument()
    fireEvent.click(within(screen.getByRole('region', { name: 'Não encontrados' })).getByRole('button', { name: /Classificar a causa: Prefeitura X/ }))
    const modal = await screen.findByRole('dialog')
    expect(within(modal).getByRole('button', { name: 'Salvar a causa' })).toBeDisabled()
    fireEvent.change(within(modal).getByRole('combobox', { name: /Causa/ }), { target: { value: 'falha_conector' } })
    fireEvent.click(within(modal).getByRole('button', { name: 'Salvar a causa' }))
    await waitFor(() => expect(chamar).toHaveBeenCalledWith('POST', '/plataforma/pesquisa/cobertura/resultados/r-2/causa', { causa: 'falha_conector', detalhe: null }))
  })
  it('quem não é da plataforma não busca nada', () => {
    acesso.superadmin = false
    abrir()
    expect(screen.getByText(/só da equipe da plataforma/)).toBeInTheDocument()
    expect(chamar).not.toHaveBeenCalled()
  })
  it('lê o lote: link ou número de controle, órgão opcional, e aponta a linha sem identificação', () => {
    expect(lerLinhas('https://pncp.gov.br/app/editais/78200482000110/2026/298 ; Prefeitura; de Y\n\n78200482000110-1-000298/2026\nedital 12')).toEqual({
      itens: [{ referencia: 'https://pncp.gov.br/app/editais/78200482000110/2026/298', orgaoNome: 'Prefeitura; de Y' }, { referencia: '78200482000110-1-000298/2026', orgaoNome: null }],
      invalidas: [4],
    })
  })
  it('arredonda para baixo e monta os meses no fuso de São Paulo', () => {
    expect(percentual(9496, 10000)).toBe('94,9')
    expect(ultimosMeses(new Date('2027-01-01T01:00:00Z')).slice(0, 2)).toEqual(['2026-12-01', '2026-11-01'])
  })
})
