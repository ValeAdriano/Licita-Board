// Host do link de origem do PNCP (linkSistemaOrigem) -> plataforma de disputa. Ordem importa: primeiro que casar.
const MAPA: [RegExp, string][] = [
  [/portaldecompraspublicas\.com\.br$/, 'Portal de Compras Públicas'],
  [/(^|\.)bll\.org\.br$|bllcompras/, 'BLL'],
  [/(^|\.)bnc\.org\.br$/, 'BNC'],
  [/comprasbr/, 'ComprasBR'],
  [/licitanet/, 'Licitanet'],
  [/licitacoes-e/, 'Licitações-e'],
  [/comprasnet|cnetmobile|(^|\.)compras\.gov\.br$/, 'Compras.gov.br'],
];

export function classificarPlataforma(host: string | null | undefined): string {
  const h = (host ?? '').trim().toLowerCase().replace(/^www\./, '');
  if (!h) return 'Não informado';
  return MAPA.find(([re]) => re.test(h))?.[1] ?? h;
}
