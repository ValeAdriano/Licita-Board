import { describe, expect, it } from 'vitest';
import { gerarRelatorio } from './relatorio-importacao.js';

describe('relatório da importação da agenda', () => {
  it('mostra o destino de cada linha com os valores originais e sem deixar fórmula passar', () => {
    const csv = gerarRelatorio(['Órgão', 'Obs'], [
      { linha: 2, resultado: 'inconsistente', motivos: ['edital não encontrado', 'sem hora'], dados: ['Município "X"', '=HYPERLINK("http://x")'], numeroEdital: null },
      { linha: 3, resultado: 'importada', motivos: [], dados: ['Y'], numeroEdital: '12/2026' },
    ]);
    const linhas = csv.replace('﻿', '').trimEnd().split('\r\n');
    expect(linhas[0]).toBe('Linha;Resultado;Motivos;Edital encontrado;Órgão;Obs');
    expect(linhas[1]).toBe(`2;Inconsistente;"edital não encontrado; sem hora";;"Município ""X""";"'=HYPERLINK(""http://x"")"`);
    expect(linhas[2]).toBe('3;Importada;;12/2026;Y;');
  });
});
