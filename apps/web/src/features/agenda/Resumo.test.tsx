import { render, screen } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { expect, it, vi } from 'vitest'
import { chamar } from '../../api/cliente'
import { Resumo } from './Resumo'

vi.mock('../../api/cliente', async (original) => ({ ...(await original<object>()), chamar: vi.fn() }))

const ontem = new Date(Date.now() - 86_400_000).toISOString()
const evento = (id: string, tipo: string) => ({
  id, tipo, status: 'sugerido', dataLimite: ontem, dataInterna: null, provisorio: false, regraValidada: true, origemPrazo: 'regra', clausula: null, aviso: null, responsavelId: null,
  responsavel: null, acompanhamentoId: 'ac', prioridade: 'media', statusAcompanhamento: 'acompanhando', editalId: 'ed', numeroEdital: null, orgao: 'Prefeitura Fictícia', municipio: null, uf: 'SP',
})

it('resposta do órgão atrasada pede atenção, mas não é prazo perdido da empresa', async () => {
  vi.mocked(chamar).mockResolvedValue([evento('1', 'resposta_administracao'), evento('2', 'impugnacao')] as never)
  render(<MemoryRouter><Resumo empresaId="e1" /></MemoryRouter>)
  expect(await screen.findByText('Resposta do órgão atrasada')).toBeVisible()
  expect(screen.getByText('Prazo perdido').nextElementSibling).toHaveTextContent(/^1$/)
  expect(screen.getAllByRole('link')).toHaveLength(2)
})
