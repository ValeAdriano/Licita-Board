import { describe, expect, it } from 'vitest'
import { aberturaIso, camposProntos } from './EnviarEdital'

const ok = {
  cnpj: '12.345.678/0001-95', orgao: 'Prefeitura de Exemplo', uf: 'PR', municipio: 'Curitiba', numero: '12/2026',
  objeto: 'Aquisição de veículos para a saúde', abertura: '2026-12-20T10:00', link: '', confirmo: true,
}

describe('EnviarEdital', () => {
  it('libera o envio só com os campos mínimos válidos e a confirmação de que fica público', () => {
    expect(camposProntos(ok)).toBe(true)
    expect(camposProntos({ ...ok, confirmo: false })).toBe(false)
    expect(camposProntos({ ...ok, cnpj: '12.345.678/0001-90' })).toBe(false) // dígito verificador
    expect(camposProntos({ ...ok, abertura: '' })).toBe(false)
    expect(camposProntos({ ...ok, objeto: 'curto' })).toBe(false)
    expect(camposProntos({ ...ok, link: 'http://inseguro.exemplo' })).toBe(false)
    expect(camposProntos({ ...ok, link: 'https://prefeitura.exemplo.gov.br/edital' })).toBe(true)
  })
  it('abertura digitada vale como horário de Brasília', () => {
    expect(aberturaIso('2026-12-20T10:00')).toBe('2026-12-20T10:00:00-03:00')
  })
})
