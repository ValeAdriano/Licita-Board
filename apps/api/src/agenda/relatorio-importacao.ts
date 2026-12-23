import { celula } from './csv.js';

export interface LinhaRelatorio { linha: number; resultado: string | null; motivos: string[]; dados: string[]; numeroEdital: string | null }

const RESULTADO: Record<string, string> = { nova: 'Nova', duplicada: 'Duplicada', inconsistente: 'Inconsistente', importada: 'Importada' };

// CSV para Excel, com as mesmas defesas da exportação da agenda (célula que começa com = + - @ não vira fórmula).
export function gerarRelatorio(colunas: string[], linhas: LinhaRelatorio[]): string {
  const cab = ['Linha', 'Resultado', 'Motivos', 'Edital encontrado', ...colunas];
  const corpo = linhas.map((l) => [
    String(l.linha), RESULTADO[l.resultado ?? ''] ?? '', l.motivos.join('; '), l.numeroEdital ?? '', ...colunas.map((_, i) => l.dados[i] ?? ''),
  ]);
  return `﻿${[cab, ...corpo].map((l) => l.map(celula).join(';')).join('\r\n')}\r\n`;
}
