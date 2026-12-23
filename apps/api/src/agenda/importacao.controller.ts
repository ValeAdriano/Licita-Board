import { Body, Controller, Get, HttpCode, NotFoundException, Param, ParseUUIDPipe, Post, Query, Req, Res } from '@nestjs/common';
import type { Response } from 'express';
import { type Transaction, sql } from 'kysely';
import { z } from 'zod';
import { type RequisicaoVV, dadosDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao } from '../auth/sessao.guard.js';
import { ContextoService } from '../db/contexto.service.js';
import type { Database } from '../db/db.module.js';
import { type LinhaRelatorio, gerarRelatorio } from './relatorio-importacao.js';

const RESULTADOS = ['nova', 'duplicada', 'inconsistente', 'importada'] as const;
// O banco confere os nomes dos campos, a faixa das colunas e as combinações obrigatórias.
const mapeamentoSchema = z.object({ mapeamento: z.record(z.string().max(40), z.number().int().min(0).max(999)) }).strict();
const linhasSchema = z.object({
  resultado: z.enum(RESULTADOS).optional(), depois: z.coerce.number().int().min(0).default(0), limite: z.coerce.number().int().min(1).max(200).default(50),
}).strict();

// Importação da planilha da agenda (spec 05, RF-05.13). A API só pede e mostra: o worker lê o arquivo e classifica as linhas; quem grava na
// agenda é priv.confirmar_importacao_agenda, depois que a pessoa vê a prévia. Tudo exige agenda/cadastrar: a planilha pode ter custo e margem.
@Controller('empresas/:empresa/agenda/importacoes')
export class ImportacaoAgendaController {
  constructor(private readonly contexto: ContextoService) {}

  private q<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), fn);
  }

  @Permissao('agenda', 'cadastrar')
  @Post()
  @HttpCode(202)
  async criar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Body() corpo: unknown) {
    const d = validar(z.object({ documentoId: z.uuid() }).strict(), corpo);
    const r = await this.q(req, async (tx) => (await sql<{ id: string }>`select priv.solicitar_importacao_agenda(${empresa}::uuid, ${d.documentoId}::uuid) as id`.execute(tx)).rows[0]);
    return { id: r?.id, status: 'enviada' };
  }

  @Permissao('agenda', 'cadastrar')
  @Get()
  listar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string) {
    return this.q(req, async (tx) => (await sql`
      select id, status, erro, resumo, created_at as "criadaEm" from priv.importacoes_agenda
       where empresa_id = ${empresa}::uuid order by created_at desc limit 20`.execute(tx)).rows);
  }

  @Permissao('agenda', 'cadastrar')
  @Get(':id')
  async obter(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    const r = await this.q(req, async (tx) => (await sql`
      select i.id, i.status, i.erro, i.aba, i.abas_ignoradas as "abasIgnoradas", i.colunas, i.mapeamento, i.resumo, i.created_at as "criadaEm",
             i.confirmada_em as "confirmadaEm",
             (select coalesce(jsonb_agg(x.dados order by x.linha), '[]') from (
                select l.linha, l.dados from priv.importacao_agenda_linhas l where l.importacao_id = i.id order by l.linha limit 3) x) as amostra
        from priv.importacoes_agenda i where i.id = ${id}::uuid and i.empresa_id = ${empresa}::uuid`.execute(tx)).rows[0]);
    if (!r) throw new NotFoundException();
    return r;
  }

  @Permissao('agenda', 'cadastrar')
  @Get(':id/linhas')
  linhas(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Query() consulta: unknown) {
    const f = validar(linhasSchema, consulta);
    return this.q(req, async (tx) => {
      await this.existe(tx, empresa, id);
      return (await sql`
        select l.linha, l.resultado, l.motivos, l.dados, e.id as "editalId", e.numero_edital as "numeroEdital", left(e.objeto, 200) as objeto,
               l.acompanhamento_id as "acompanhamentoId"
          from priv.importacao_agenda_linhas l left join pub.editais e on e.id = l.edital_id
         where l.importacao_id = ${id}::uuid and l.empresa_id = ${empresa}::uuid and l.linha > ${f.depois}
           and (${f.resultado ?? null}::text is null or l.resultado = ${f.resultado ?? null})
         order by l.linha limit ${f.limite}`.execute(tx)).rows;
    });
  }

  // Relatório da importação: o destino de cada linha, com os valores originais da planilha.
  @Permissao('agenda', 'cadastrar')
  @Get(':id/relatorio.csv')
  async relatorio(@Req() req: RequisicaoVV, @Res({ passthrough: true }) res: Response, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    const { colunas, linhas } = await this.q(req, async (tx) => ({
      colunas: await this.existe(tx, empresa, id),
      linhas: (await sql<LinhaRelatorio>`
        select l.linha, l.resultado, l.motivos, l.dados, e.numero_edital as "numeroEdital"
          from priv.importacao_agenda_linhas l left join pub.editais e on e.id = l.edital_id
         where l.importacao_id = ${id}::uuid and l.empresa_id = ${empresa}::uuid order by l.linha`.execute(tx)).rows,
    }));
    res.set({ 'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="importacao-agenda.csv"', 'Cache-Control': 'no-store' });
    return gerarRelatorio(colunas, linhas);
  }

  @Permissao('agenda', 'cadastrar')
  @Post(':id/mapeamento')
  @HttpCode(202)
  async mapear(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(mapeamentoSchema, corpo);
    await this.q(req, (tx) => sql`select priv.mapear_importacao_agenda(${empresa}::uuid, ${id}::uuid, ${JSON.stringify(d.mapeamento)}::jsonb)`.execute(tx));
    return { status: 'calculando' };
  }

  @Permissao('agenda', 'cadastrar')
  @Post(':id/confirmar')
  @HttpCode(200)
  async confirmar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(mapeamentoSchema, corpo); // o da prévia que a pessoa viu
    const r = await this.q(req, async (tx) => (await sql<{ resumo: Record<string, number> }>`
      select priv.confirmar_importacao_agenda(${empresa}::uuid, ${id}::uuid, ${JSON.stringify(d.mapeamento)}::jsonb) as resumo`.execute(tx)).rows[0]);
    return r?.resumo;
  }

  private async existe(tx: Transaction<Database>, empresa: string, id: string): Promise<string[]> {
    const r = (await sql<{ colunas: string[] }>`select colunas from priv.importacoes_agenda where id = ${id}::uuid and empresa_id = ${empresa}::uuid`.execute(tx)).rows[0];
    if (!r) throw new NotFoundException();
    return r.colunas;
  }
}
