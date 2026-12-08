import { createHash } from 'node:crypto';
import { Body, Controller, Delete, Get, HttpCode, HttpException, HttpStatus, Inject, Param, Post, Req, Res } from '@nestjs/common';
import type { Response } from 'express';
import { sql } from 'kysely';
import { z } from 'zod';
import { LimitePorIp, novoToken } from '../auth/auth.service.js';
import { type RequisicaoVV, dadosDe, ipDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao, Publico } from '../auth/sessao.guard.js';
import { CONFIG } from '../tokens.js';
import type { Config } from '../config.js';
import { ContextoService } from '../db/contexto.service.js';
import { type EventoFeed, gerarIcsAssinatura } from './ics.js';

const FORMATO = /^[A-Za-z0-9_-]{43}$/; // 32 bytes em base64url
const CACHE_MS = 5 * 60_000;
const criarSchema = z.object({ stepUp: z.uuid().nullable().optional() }).strict();

// Em log: /calendario/<qualquer coisa> vira /calendario/*** (o Caddy faz o mesmo no registro de acesso).
export const redigirUrl = (url: string | undefined): string | undefined => url?.replace(/(\/calendario\/)[^/?#]+/gi, '$1***');

// Assinatura de calendário (spec fase-13 §5.1): o link .ics é credencial de longa duração, só leitura, por pessoa e empresa.
@Controller()
export class CalendarioController {
  private readonly limite: LimitePorIp;
  // Cache só do .ics gerado; a validade do token é conferida no banco a CADA pedido (revogação e perda de acesso valem na hora).
  private readonly cache = new Map<string, { ate: number; corpo: string; etag: string }>();

  constructor(
    private readonly contexto: ContextoService,
    @Inject(CONFIG) private readonly config: Config,
  ) {
    this.limite = new LimitePorIp(config.CALENDARIO_LIMITE_MIN);
  }

  private base(): string {
    return (this.config.APP_URL || this.config.CORS_ORIGINS[0] || '').replace(/\/$/, '');
  }

  @Permissao('agenda', 'visualizar')
  @Get('empresas/:empresa/calendario/assinatura')
  async estado(@Req() req: RequisicaoVV, @Param('empresa') empresa: string) {
    const r = await this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), async (tx) => (await sql<{ criadaEm: Date; ultimoUsoEm: Date | null }>`
      select created_at as "criadaEm", ultimo_uso_em as "ultimoUsoEm" from priv.calendario_assinaturas
       where empresa_id = ${empresa}::uuid and usuario_id = core.usuario_atual() and revogado_em is null
         and coalesce(ultimo_uso_em, created_at) > now() - interval '90 days'`.execute(tx)).rows[0]);
    return r ? { ativa: true, ...r } : { ativa: false };
  }

  // Cria ou rotaciona (a anterior é revogada). O token só aparece aqui, uma vez.
  @Permissao('agenda', 'visualizar')
  @Post('empresas/:empresa/calendario/assinatura')
  async criar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Body() corpo: unknown) {
    const d = validar(criarSchema, corpo);
    const token = novoToken();
    const hash = createHash('sha256').update(token).digest();
    await this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), (tx) =>
      sql`select priv.criar_assinatura_calendario(${empresa}::uuid, ${hash}::bytea, ${d.stepUp ?? null}::uuid)`.execute(tx));
    this.cache.clear();
    return { url: `${this.base()}/api/calendario/${token}.ics` };
  }

  @Permissao('agenda', 'visualizar')
  @Delete('empresas/:empresa/calendario/assinatura')
  @HttpCode(204)
  async revogar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string): Promise<void> {
    await this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), (tx) =>
      sql`select priv.revogar_assinatura_calendario(${empresa}::uuid)`.execute(tx));
    this.cache.clear();
  }

  // Público: qualquer falha (formato, token, revogada, sem permissão) é o mesmo 404 de corpo vazio.
  @Publico()
  @Get('calendario/:token.ics')
  async feed(@Req() req: RequisicaoVV, @Res() res: Response, @Param('token') token: string): Promise<void> {
    if (!this.limite.permitir(ipDe(req))) throw new HttpException('Muitas tentativas. Tente mais tarde.', HttpStatus.TOO_MANY_REQUESTS);
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('X-Robots-Tag', 'noindex');
    res.setHeader('Cache-Control', 'private, no-store');
    if (!FORMATO.test(token)) {
      res.status(404).end();
      return;
    }
    const hash = createHash('sha256').update(token).digest();
    const chave = hash.toString('hex');
    const agora = Date.now();
    let e = this.cache.get(chave);
    if (e && e.ate >= agora) {
      const valida = await this.contexto.semSessao(async (tx) =>
        (await sql<{ v: string | null }>`select priv.validar_assinatura_calendario(${hash}::bytea) as v`.execute(tx)).rows[0]?.v ?? null);
      if (!valida) {
        this.cache.delete(chave);
        res.status(404).end();
        return;
      }
    } else {
      this.cache.delete(chave);
      const r = await this.contexto.semSessao(async (tx) =>
        (await sql<{ r: EventoFeed[] | null }>`select priv.feed_calendario(${hash}::bytea) as r`.execute(tx)).rows[0]?.r ?? null);
      if (!r) {
        res.status(404).end();
        return;
      }
      const corpo = gerarIcsAssinatura(r, this.base());
      e = { ate: agora + CACHE_MS, corpo, etag: `"${createHash('sha256').update(corpo).digest('base64url').slice(0, 27)}"` };
      if (this.cache.size > 1000) for (const [k, v] of this.cache) if (v.ate < agora) this.cache.delete(k);
      this.cache.set(chave, e);
    }
    res.setHeader('ETag', e.etag);
    if (req.headers['if-none-match'] === e.etag) {
      res.status(304).end();
      return;
    }
    res.status(200).type('text/calendar; charset=utf-8').send(e.corpo);
  }
}
