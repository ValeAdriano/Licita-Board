import { Body, Controller, ForbiddenException, Get, HttpCode, NotFoundException, Param, ParseUUIDPipe, Post, Query, Req } from '@nestjs/common';
import { type Transaction, sql } from 'kysely';
import { z } from 'zod';
import { type RequisicaoVV, dadosDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao } from '../auth/sessao.guard.js';
import { ContextoService } from '../db/contexto.service.js';
import type { Database } from '../db/db.module.js';

const listaSchema = z.object({ abertos: z.enum(['0', '1']).default('1') }).strict();
const resolverSchema = z.object({ nota: z.string().trim().max(500).nullable().optional() }).strict();

// Auditoria de qualidade dos dados (spec fase-13 §3): a API só LÊ (RLS decide) e marca "resolvido" pela função do banco,
// que confere permissão e estado (P0002 → 404, 22023 → 400 pelo ContextoService). O detalhe do achado já nasce sem PII.
@Controller()
export class QualidadeController {
  constructor(private readonly contexto: ContextoService) {}

  private q<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), fn);
  }

  @Permissao('relatorios', 'visualizar')
  @Get('empresas/:empresa/qualidade/achados')
  achados(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Query() consulta: unknown) {
    const f = validar(listaSchema, consulta);
    const filtro = f.abertos === '1' ? sql`and resolvido_em is null` : sql``;
    return this.q(req, async (tx) => (await sql`
      select id, codigo, gravidade, tabela, registro_id as "registroId", detalhe, created_at as "criadoEm", resolvido_em as "resolvidoEm", nota
        from ops.qualidade_achados where empresa_id = ${empresa}::uuid ${filtro}
       order by case gravidade when 'alta' then 0 when 'media' then 1 else 2 end, created_at desc limit 200`.execute(tx)).rows);
  }

  @Permissao('relatorios', 'editar')
  @Post('empresas/:empresa/qualidade/achados/:id/resolver')
  @HttpCode(204)
  async resolver(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(resolverSchema, corpo ?? {});
    await this.q(req, async (tx) => {
      // O achado precisa ser da empresa da rota (a função só confere a permissão na empresa dona do achado).
      if (!(await sql`select 1 from ops.qualidade_achados where id = ${id}::uuid and empresa_id = ${empresa}::uuid`.execute(tx)).rows.length) throw new NotFoundException();
      await sql`select ops.resolver_achado_qualidade(${id}::uuid, ${d.nota ?? null})`.execute(tx);
    });
  }

  // Plataforma (SUPERADMIN): 403 explícito em vez de lista vazia que pareceria "tudo bem" (mesmo padrão da cobertura da pesquisa).
  private soSuperadmin<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.q(req, async (tx) => {
      if (!(await sql<{ s: boolean }>`select core.is_superadmin() as s`.execute(tx)).rows[0]?.s) throw new ForbiddenException();
      return fn(tx);
    });
  }

  @Get('plataforma/qualidade')
  painel(@Req() req: RequisicaoVV) {
    return this.soSuperadmin(req, async (tx) => {
      const porCodigo = (await sql`
        select codigo, count(*)::int as total, count(*) filter (where gravidade = 'alta')::int as altas
          from ops.qualidade_achados where empresa_id is null and resolvido_em is null group by codigo order by count(*) desc, codigo`.execute(tx)).rows;
      const achados = (await sql`
        select id, codigo, gravidade, tabela, registro_id as "registroId", detalhe, created_at as "criadoEm"
          from ops.qualidade_achados where empresa_id is null and resolvido_em is null order by created_at desc limit 200`.execute(tx)).rows;
      const rodadas = (await sql`
        select id, iniciada_em as "iniciadaEm", concluida_em as "concluidaEm", erro, achados, expurgados
          from ops.qualidade_rodadas order by iniciada_em desc limit 14`.execute(tx)).rows;
      return { porCodigo, achados, rodadas };
    });
  }

  @Post('plataforma/qualidade/achados/:id/resolver')
  @HttpCode(204)
  async resolverPlataforma(@Req() req: RequisicaoVV, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(resolverSchema, corpo ?? {});
    await this.soSuperadmin(req, (tx) => sql`select ops.resolver_achado_qualidade(${id}::uuid, ${d.nota ?? null})`.execute(tx));
  }
}
