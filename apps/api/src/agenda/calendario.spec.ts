import { describe, expect, it } from 'vitest';
import { redigirUrl } from './calendario.controller.js';
import { type EventoFeed, gerarIcsAssinatura } from './ics.js';

const ev: EventoFeed = {
  evento_id: '0193a000-0000-7000-8000-000000000001', tipo: 'impugnacao', status: 'sugerido', data_limite_legal: '2026-12-16T13:00:00+00:00',
  provisorio: true, acompanhamento_id: '0193a000-0000-7000-8000-000000000002', updated_at: '2026-12-08T10:00:00+00:00',
};

describe('gerarIcsAssinatura', () => {
  const ics = gerarIcsAssinatura([ev, { ...ev, evento_id: 'e2', tipo: 'disputa', status: 'protocolado', provisorio: false }], 'https://app.vv.test');
  const sem = ics.replace(/\r\n /g, '');

  it('não leva dado sensível (CNPJ, valor, órgão, objeto, edital, responsável, CPF)', () => {
    const proibidos = [/\d{2}\.\d{3}\.\d{3}\/\d{4}-\d{2}/, /\b\d{14}\b/, /\d{3}\.\d{3}\.\d{3}-\d{2}/, /\b\d{11}\b/, /R\$/, /Órgão/i, /Objeto/i, /Edital/i, /Responsável/i, /Prefeitura/i];
    for (const p of proibidos) expect(sem, String(p)).not.toMatch(p);
  });
  it('resumo genérico, link do acompanhamento e data provisória', () => {
    expect(sem).toContain('SUMMARY:Prazo · Impugnação');
    expect(sem).toContain('SUMMARY:Disputa');
    expect(sem).toContain('Abra no VV Licitações: https://app.vv.test/agenda/acompanhamentos/0193a000-0000-7000-8000-000000000002');
    expect(sem).toContain('Data provisória');
  });
  it('UID estável (o mesmo do download), SEQUENCE/LAST-MODIFIED de updated_at, alarme só em aberto e linhas dobradas', () => {
    expect(sem).toContain('UID:0193a000-0000-7000-8000-000000000001@vv-licitacoes');
    expect(sem).toContain('LAST-MODIFIED:20261208T100000Z');
    expect(sem).toContain(`SEQUENCE:${String(Math.floor(Date.parse(ev.updated_at) / 1000))}`);
    expect(ics.match(/BEGIN:VALARM/g)).toHaveLength(1);
    expect(ics.split('\r\n').every((l) => Buffer.byteLength(l) <= 75)).toBe(true);
    expect(gerarIcsAssinatura([ev], 'https://x')).toBe(gerarIcsAssinatura([ev], 'https://x'));
  });
});

describe('redigirUrl', () => {
  it('esconde o token na URL do log', () => {
    expect(redigirUrl('/calendario/abcDEF123_-abcDEF123_-abcDEF123_-abcDEF12345.ics?x=1')).toBe('/calendario/***?x=1');
    expect(redigirUrl('/calendario/abcDEF.ICS')).toBe('/calendario/***');
    expect(redigirUrl('/Calendario/abcDEF')).toBe('/Calendario/***');
    expect(redigirUrl('/calendario/abcDEF%2Eics')).toBe('/calendario/***');
    expect(redigirUrl('/health')).toBe('/health');
  });
});
