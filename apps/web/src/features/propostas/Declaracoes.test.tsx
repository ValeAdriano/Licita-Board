import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, expect, it, vi } from 'vitest'
import { chamar } from '../../api/cliente'
import { Declaracoes } from './Declaracoes'

vi.mock('../../api/cliente', () => ({ chamar: vi.fn(), ErroApi: class ErroApi extends Error {} }))

vi.mock('../../auth/sessao', () => ({ useSessao: () => ({ stepUp: vi.fn() }) }))

const base = {
  texto: 'A {{empresa}} declara que cumpre.', origem: 'Anexo IV, p. 32', representanteId: null, local: null, aprovadaPor: null, aprovadaEm: null, arquivoSha256: null, geradaEm: null, temPdf: false,
}
const rascunho = { ...base, id: 'd1', titulo: 'Menor aprendiz', status: 'rascunho', textoPronto: 'A Alfa Ltda declara que cumpre.', pendencias: ['escolha quem assina'] }
const pronta = { ...base, id: 'd2', titulo: 'Fato impeditivo', status: 'rascunho', textoPronto: 'Texto', pendencias: [], versao: 'v'.repeat(32) }
const final = { ...base, id: 'd3', titulo: 'Elaboração independente', status: 'final', textoPronto: 'Texto', pendencias: [], arquivoSha256: 'a'.repeat(64), geradaEm: '2026-12-23T10:00:00-03:00' }

function abrir(lista: object[], pode = true, trechos: object = { lido: true, trechos: [] }) {
  vi.mocked(chamar).mockImplementation(async (metodo: string, caminho: string) => (metodo !== 'GET' ? { id: 'novo' } : caminho.endsWith('/trechos') ? trechos : lista) as never)
  render(<Declaracoes empresaId="e1" acompanhamentoId="a1" representantes={[{ id: 'r1', nome: 'Ana' }]} podeCadastrar={pode} podeEditar={pode} podeAprovar={pode} />)
}
const cartao = (titulo: string) => within(screen.getByRole('region', { name: `Declaração ${titulo}` }))
beforeEach(() => vi.mocked(chamar).mockReset())

it('pendência impede aprovar e aparece escrita', async () => {
  abrir([rascunho, pronta])
  await screen.findByText('escolha quem assina')
  expect(cartao('Menor aprendiz').getByRole('button', { name: /Aprovar/ })).toBeDisabled()
  expect(cartao('Fato impeditivo').getByRole('button', { name: /Aprovar/ })).toBeEnabled()
  await userEvent.click(cartao('Fato impeditivo').getByRole('button', { name: /Aprovar/ }))
  expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/declaracoes/d2/aprovar', { versao: 'v'.repeat(32), stepUp: null })
})

it('cria com o texto colado, sem inventar os dados que faltam', async () => {
  abrir([])
  await screen.findByText('Nenhuma declaração criada ainda.')
  await userEvent.click(screen.getByRole('button', { name: 'Nova declaração' }))
  expect(screen.getByRole('button', { name: 'Salvar declaração' })).toBeDisabled()
  await userEvent.type(screen.getByRole('textbox', { name: 'Título' }), 'Menor aprendiz')
  await userEvent.click(screen.getByRole('textbox', { name: /Texto oficial/ }))
  await userEvent.paste('A {{empresa}} declara que cumpre.')
  await userEvent.click(screen.getByRole('button', { name: 'Salvar declaração' }))
  expect(chamar).toHaveBeenCalledWith('POST', '/empresas/e1/acompanhamentos/a1/declaracoes', { titulo: 'Menor aprendiz', texto: 'A {{empresa}} declara que cumpre.', origem: null, representanteId: null, local: null })
})

it('excluir pede confirmação', async () => {
  abrir([rascunho])
  await userEvent.click(await screen.findByRole('button', { name: 'Excluir' }))
  expect(chamar).not.toHaveBeenCalledWith('DELETE', expect.anything())
  await userEvent.click(screen.getByRole('button', { name: 'Excluir este rascunho' }))
  await waitFor(() => expect(chamar).toHaveBeenCalledWith('DELETE', '/empresas/e1/declaracoes/d1'))
})

it('quem só visualiza baixa a final e não altera nada', async () => {
  abrir([rascunho, final], false)
  await screen.findByText('Elaboração independente')
  expect(screen.getAllByRole('button').map((b) => b.textContent)).toEqual(['Baixar Word (.docx)'])
})

it('trecho do edital vira declaração com título e origem, sem texto inventado', async () => {
  abrir([], true, { lido: true, trechos: [{ arquivo: 'Anexos.pdf', pagina: 32, texto: 'DECLARAÇÃO DE MENOR' }] })
  await userEvent.click(await screen.findByText('Onde o edital fala em declaração (1 trecho)'))
  await userEvent.click(screen.getByRole('button', { name: 'Criar declaração: DECLARAÇÃO DE MENOR' }))
  expect(screen.getByRole('textbox', { name: 'Título' })).toHaveValue('DECLARAÇÃO DE MENOR')
  expect(screen.getByRole('textbox', { name: /Onde está no edital/ })).toHaveValue('Anexos.pdf, p. 32')
  expect(screen.getByRole('textbox', { name: /Texto oficial/ })).toHaveValue('')
  expect(screen.getByRole('textbox', { name: 'Título' })).toHaveFocus()
  // com o formulário aberto, outro trecho não apaga o que já foi colado
  expect(screen.getByRole('button', { name: 'Criar declaração: DECLARAÇÃO DE MENOR' })).toBeDisabled()
})

it('edital ainda não lido não parece edital sem declaração', async () => {
  abrir([], true, { lido: false, trechos: [] })
  await screen.findByText(/ainda não foi lido/)
  expect(screen.queryByText(/não achou a palavra/)).toBeNull()
})
