import { Body, Controller, Delete, Get, HttpCode, NotFoundException, Param, ParseUUIDPipe, Post, Put, Req, ServiceUnavailableException } from '@nestjs/common';
import { type Transaction, sql } from 'kysely';
import { z } from 'zod';
import { type RequisicaoVV, dadosDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao } from '../auth/sessao.guard.js';
import { ContextoService } from '../db/contexto.service.js';
import type { Database } from '../db/db.module.js';
import { S3Servico } from '../documentos/s3.service.js';

const declaracaoSchema = z.object({
  titulo: z.string().trim().min(3).max(200), texto: z.string().trim().min(10).max(20000), origem: z.string().trim().max(200).nullable().optional(),
  representanteId: z.uuid().nullable().optional(), local: z.string().trim().max(120).nullable().optional(),
}).strict();
const aprovarSchema = z.object({ versao: z.string().length(32), stepUp: z.uuid().nullable().optional() }).strict();
const downloadSchema = z.object({ formato: z.enum(['docx', 'pdf']).default('docx') }).strict();

// Declarações do edital (spec fase-08 §8): a pessoa cola o texto oficial do anexo; o banco preenche os dados e congela na aprovação; o worker
// gera o documento com hash. Nunca envia ao portal (regra 17).
@Controller()
export class DeclaracoesController {
  constructor(private readonly contexto: ContextoService, private readonly s3: S3Servico) {}

  private q<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), fn);
  }

  @Permissao('propostas', 'visualizar')
  @Get('empresas/:empresa/acompanhamentos/:id/declaracoes')
  listar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    return this.q(req, async (tx) => (await sql`
      select d.id, d.titulo, d.texto, d.origem, d.representante_id as "representanteId", d.local_assinatura as local, d.status, m.texto as "textoPronto", m.pendencias, m.versao,
             u.nome as "aprovadaPor", d.aprovado_em as "aprovadaEm", d.arquivo_sha256 as "arquivoSha256", d.gerado_em as "geradaEm", d.arquivo_pdf_chave is not null as "temPdf"
        from priv.declaracoes d
        cross join lateral priv.montar_declaracao(d.empresa_id, d.id) m
        left join core.usuarios u on u.id = d.aprovado_por
       where d.acompanhamento_id = ${id}::uuid and d.empresa_id = ${empresa}::uuid and d.deleted_at is null
       order by d.created_at, d.id`.execute(tx)).rows);
  }

  // Onde o edital fala em declaração (8.4): trechos literais, para a pessoa decidir o que é exigido. `lido` = false: o edital ainda não tem texto.
  @Permissao('propostas', 'visualizar')
  @Get('empresas/:empresa/acompanhamentos/:id/declaracoes/trechos')
  trechos(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    return this.q(req, async (tx) => (await sql`select lido, trechos from priv.trechos_declaracao(${empresa}::uuid, ${id}::uuid)`.execute(tx)).rows[0]);
  }

  private async salvar(req: RequisicaoVV, empresa: string, acomp: string | null, id: string | null, corpo: unknown) {
    const d = validar(declaracaoSchema, corpo);
    const r = await this.q(req, (tx) => sql<{ id: string }>`
      select priv.salvar_declaracao(${empresa}::uuid, ${acomp}::uuid, ${id}::uuid, ${d.titulo}, ${d.texto}, ${d.origem ?? null}, ${d.representanteId ?? null}::uuid, ${d.local ?? null}) as id`.execute(tx));
    return { id: r.rows[0]?.id };
  }

  @Permissao('propostas', 'cadastrar')
  @Post('empresas/:empresa/acompanhamentos/:id/declaracoes')
  @HttpCode(201)
  criar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    return this.salvar(req, empresa, id, null, corpo);
  }

  @Permissao('propostas', 'cadastrar')
  @Put('empresas/:empresa/declaracoes/:id')
  editar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    return this.salvar(req, empresa, null, id, corpo);
  }

  @Permissao('propostas', 'cadastrar')
  @Delete('empresas/:empresa/declaracoes/:id')
  @HttpCode(204)
  async excluir(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    await this.q(req, (tx) => sql`select priv.excluir_declaracao(${empresa}::uuid, ${id}::uuid)`.execute(tx));
  }

  @Permissao('propostas', 'cadastrar')
  @Post('empresas/:empresa/declaracoes/:id/duplicar')
  @HttpCode(201)
  async duplicar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    const r = await this.q(req, (tx) => sql<{ id: string }>`select priv.duplicar_declaracao(${empresa}::uuid, ${id}::uuid) as id`.execute(tx));
    return { id: r.rows[0]?.id };
  }

  @Permissao('propostas', 'aprovar')
  @Post('empresas/:empresa/declaracoes/:id/aprovar')
  @HttpCode(202)
  async aprovar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(aprovarSchema, corpo);
    // `versao` é a do texto lido na tela. Mesma reautenticação da proposta final (step-up 'proposta_final'); o banco confere o token.
    await this.q(req, (tx) => sql`select priv.aprovar_declaracao(${empresa}::uuid, ${id}::uuid, ${d.versao}, ${d.stepUp ?? null}::uuid)`.execute(tx));
    return { status: 'gerando_documento' };
  }

  @Permissao('propostas', 'editar')
  @Post('empresas/:empresa/declaracoes/:id/devolver')
  @HttpCode(204)
  async devolver(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    await this.q(req, (tx) => sql`select priv.devolver_declaracao(${empresa}::uuid, ${id}::uuid)`.execute(tx));
  }

  @Permissao('propostas', 'visualizar')
  @Post('empresas/:empresa/declaracoes/:id/download')
  @HttpCode(200)
  async baixar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const { formato } = validar(downloadSchema, corpo ?? {});
    const r = await this.q(req, async (tx) => (await sql<{ chave: string; nome: string }>`
      select chave, nome from priv.registrar_download_gerado(${empresa}::uuid, 'declaracao', ${id}::uuid, ${formato})`.execute(tx)).rows[0]);
    if (!r) throw new NotFoundException();
    try {
      return { url: await this.s3.urlParaBaixar(r.chave, `${r.nome}.${formato}`), expiraEmSegundos: 60 };
    } catch {
      throw new ServiceUnavailableException('Armazenamento indisponível.');
    }
  }
}
