import { describe, expect, it } from 'vitest';
import { classificarPlataforma as c } from './plataformas.js';

describe('classificarPlataforma', () => {
  it.each([
    ['www.portaldecompraspublicas.com.br', 'Portal de Compras Públicas'],
    ['bll.org.br', 'BLL'], ['bllcompras.com', 'BLL'], ['bnc.org.br', 'BNC'], ['www.comprasbr.com.br', 'ComprasBR'],
    ['licitanet.com.br', 'Licitanet'], ['licitacoes-e2.bb.com.br', 'Licitações-e'],
    ['www.comprasnet.gov.br', 'Compras.gov.br'], ['cnetmobile.estaleiro.serpro.gov.br', 'Compras.gov.br'],
    ['Exemplo.Prefeitura.sp.gov.br', 'exemplo.prefeitura.sp.gov.br'], ['www.gov.br', 'gov.br'], ['compras.gov.br', 'Compras.gov.br'],
    ['site.exemplo.com.br', 'site.exemplo.com.br'], ['', 'Não informado'], [null, 'Não informado'],
  ])('%s -> %s', (h, p) => { expect(c(h)).toBe(p); });
});
