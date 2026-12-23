import { BadRequestException, Body, Controller, ForbiddenException, Get, HttpCode, NotFoundException, Param, ParseUUIDPipe, Post, Query, Req } from '@nestjs/common';
import { type Transaction, sql } from 'kysely';
import { z } from 'zod';
import { type RequisicaoVV, dadosDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao } from '../auth/sessao.guard.js';
import { ContextoService } from '../db/contexto.service.js';
import type { Database } from '../db/db.module.js';
import { cnpjValido } from '../acesso/documentos.js';
import { S3Servico } from '../documentos/s3.service.js';
import { compararVersoes } from './diff.js';
import { classificarPlataforma } from './plataformas.js';

const POR_PAGINA = 30;
const listaSchema = z.object({
  faixa: z.enum(['alta', 'media', 'baixa']).optional(),
  triagem: z.enum(['nova', 'vista', 'interesse', 'descartada_pelo_usuario']).optional(),
  pagina: z.coerce.number().int().min(1).max(1000).default(1),
  encerradas: z.enum(['0', '1']).default('0'),
}).strict();
const triagemSchema = z.object({
  triagem: z.enum(['vista', 'interesse', 'descartada_pelo_usuario']), motivo: z.string().trim().max(500).nullable().optional(),
}).strict();
const dia = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((d) => new Date(`${d}T00:00:00Z`).toISOString().startsWith(d));
const pesquisaSchema = z.object({
  fonte: z.enum(['pncp', 'comprasgov']).default('pncp'), inicio: dia, fim: dia, uf: z.string().regex(/^[A-Z]{2}$/).nullable().optional(),
}).strict();
const compararSchema = z.object({ de: z.coerce.number().int().min(1).optional(), para: z.coerce.number().int().min(1).optional() }).strict();
const importacaoSchema = z.object({ url: z.url().max(1000) }).strict();
// Upload manual (spec 04 §13): o banco valida de novo e decide (400/404); aqui só forma e tamanho.
const importacaoArquivoSchema = z.object({
  documentoId: z.uuid(), cnpj: z.string().trim().max(20).refine(cnpjValido, 'CNPJ do órgão inválido'), orgao: z.string().trim().max(300), uf: z.string().regex(/^[A-Z]{2}$/),
  municipio: z.string().trim().max(120), numero: z.string().trim().max(80), objeto: z.string().trim().max(20000),
  abertura: z.iso.datetime({ offset: true }), link: z.url().max(500).nullable().optional(),
}).strict();
const amostraSchema = z.object({
  mes: dia.refine((d) => d.endsWith('-01')),
  itens: z.array(z.object({
    referencia: z.string().trim().min(3).max(300), uf: z.string().regex(/^[A-Z]{2}$/),
    orgaoNome: z.string().trim().max(200).nullable().optional(), objetoResumo: z.string().trim().max(300).nullable().optional(),
    dataPublicacao: dia.nullable().optional(), levantadoPor: z.string().trim().max(120).nullable().optional(),
  }).strict()).min(1).max(500),
}).strict();
const apuracaoSchema = z.object({ mes: dia.refine((d) => d.endsWith('-01')) }).strict();
const causaSchema = z.object({
  causa: z.enum(['fonte_nao_coberta', 'filtro_uf_modalidade', 'falha_conector', 'janela_de_data', 'nao_publicado_no_pncp', 'outra']),
  detalhe: z.string().trim().max(500).nullable().optional(),
}).strict();
const buscaSchema = z.object({ q: z.string().trim().min(2).max(120) }).strict();

// Pesquisa de editais (spec fase-04): dado público de licitações (pub, lido por quem tem editais/visualizar em
// alguma empresa — a RLS confere), resultado por empresa (oportunidades, A x B) e ações do usuário. A API NUNCA
// escreve em pub: importação e pesquisa manual viram job; só o worker grava.
@Controller()
export class PesquisaController {
  constructor(
    private readonly contexto: ContextoService,
    private readonly s3: S3Servico,
  ) {}

  private q<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), fn);
  }

  // Estado das fontes para o banner: vazio NUNCA aparece sem a última busca bem-sucedida e o estado das fontes.
  @Get('pesquisa/estado')
  estado(@Req() req: RequisicaoVV) {
    return this.q(req, async (tx) => (await sql`
      select slug, nome, status, ativa, ultimo_sucesso_em as "ultimoSucessoEm", ultima_pesquisa_em as "ultimaPesquisaEm"
        from ops.estado_das_fontes()`.execute(tx)).rows);
  }

  @Permissao('editais', 'visualizar')
  @Get('empresas/:empresa/oportunidades')
  oportunidades(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Query() consulta: unknown) {
    const f = validar(listaSchema, consulta);
    return this.q(req, async (tx) => {
      const filtroFaixa = f.faixa ? sql`and o.faixa = ${f.faixa}` : sql``;
      const filtroTriagem = f.triagem ? sql`and o.triagem = ${f.triagem}` : sql``;
      // Prazo de propostas já vencido sai da lista por padrão (não é apagado: `encerradas=1` mostra).
      const filtroPrazo = f.encerradas === '1' ? sql`` : sql`and (e.data_encerramento_propostas is null or e.data_encerramento_propostas > now())`;
      const itens = (await sql`
        select o.id, o.nota, o.faixa, o.motivos, o.fora_dos_filtros as "foraDosFiltros", o.triagem, o.triagem_motivo as "triagemMotivo",
               i.numero_item as "numeroItem", left(i.descricao, 300) as descricao, i.quantidade::text as quantidade, i.unidade_medida as "unidadeMedida",
               i.valor_total_estimado::text as "valorTotal", i.beneficio,
               e.id as "editalId", left(e.objeto, 300) as objeto, e.modalidade, e.numero_edital as "numeroEdital",
               e.data_encerramento_propostas as "encerramentoPropostas", e.situacao,
               case when e.id_externo like 'manual:%' then null else e.link_origem end as "linkOrigem",
               g.razao_social as orgao, g.uf, g.municipio
          from priv.oportunidades o
          join pub.edital_itens i on i.id = o.item_id
          join pub.editais e on e.id = o.edital_id
          join pub.orgaos g on g.id = e.orgao_id
         where o.empresa_id = ${empresa}::uuid and not o.retirado ${filtroFaixa} ${filtroTriagem} ${filtroPrazo}
         order by o.nota desc, e.data_publicacao desc nulls last, i.numero_item
         limit ${POR_PAGINA} offset ${(f.pagina - 1) * POR_PAGINA}`.execute(tx)).rows;
      const contagem = (await sql<{ faixa: string; n: string }>`
        select o.faixa, count(*)::text as n from priv.oportunidades o join pub.editais e on e.id = o.edital_id
         where o.empresa_id = ${empresa}::uuid and not o.retirado ${filtroPrazo} group by o.faixa`.execute(tx)).rows;
      return { itens, contagem: Object.fromEntries(contagem.map((c) => [c.faixa, Number(c.n)])), pagina: f.pagina, porPagina: POR_PAGINA };
    });
  }

  @Permissao('editais', 'editar')
  @Post('empresas/:empresa/oportunidades/:id/triagem')
  @HttpCode(204)
  async triar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(triagemSchema, corpo);
    await this.q(req, (tx) => sql`select priv.triar_oportunidade(${empresa}::uuid, ${id}::uuid, ${d.triagem}, ${d.motivo ?? null})`.execute(tx));
  }

  // O que mudou entre duas versões coletadas do edital (padrão: a anterior x a atual). Só fatos; nada de conclusão jurídica.
  @Get('editais/:id/comparar')
  async comparar(@Req() req: RequisicaoVV, @Param('id', new ParseUUIDPipe()) id: string, @Query() consulta: unknown) {
    const f = validar(compararSchema, consulta);
    const r = await this.q(req, async (tx) => {
      const atual = (await sql<{ v: number }>`select versao_atual as v from pub.editais where id = ${id}::uuid`.execute(tx)).rows[0]?.v;
      if (!atual) return null;
      const para = f.para ?? atual;
      const de = f.de ?? para - 1;
      if (de < 1 || de >= para) return 'faixa' as const;
      const linhas = (await sql<{ versao: number; conteudo: unknown }>`
        select versao, conteudo from pub.edital_versoes where edital_id = ${id}::uuid and versao in (${de}, ${para})`.execute(tx)).rows;
      const a = linhas.find((l) => l.versao === de); const d = linhas.find((l) => l.versao === para);
      return a && d ? compararVersoes(de, para, a.conteudo as never, d.conteudo as never) : null;
    });
    if (r === 'faixa') throw new BadRequestException('Escolha duas versões diferentes (a primeira menor que a segunda).');
    if (!r) throw new NotFoundException();
    return r;
  }

  // Edital público com itens, arquivos e versões. Sem permissão a RLS devolve vazio: 404, sem revelar nada.
  @Get('editais/:id')
  async edital(@Req() req: RequisicaoVV, @Param('id', new ParseUUIDPipe()) id: string) {
    const r = await this.q(req, async (tx) => {
      const e = (await sql`
        select e.id, e.id_externo as "idExterno", e.numero_edital as "numeroEdital", e.processo, e.modalidade, e.modo_disputa as "modoDisputa",
               e.criterio_julgamento as "criterioJulgamento", e.srp, e.objeto, e.valor_estimado::text as "valorEstimado", e.situacao,
               e.data_publicacao as "dataPublicacao", e.data_abertura_propostas as "dataAberturaPropostas",
               e.data_encerramento_propostas as "dataEncerramentoPropostas", e.link_origem as "linkOrigem", e.link_portal as "linkPortal",
               e.versao_atual as "versaoAtual", e.origem, e.ultima_coleta_em as "ultimaColetaEm",
               g.razao_social as orgao, g.uf, g.municipio, g.cnpj
          from pub.editais e join pub.orgaos g on g.id = e.orgao_id where e.id = ${id}::uuid`.execute(tx)).rows[0];
      if (!e) return null;
      const itens = (await sql`
        select id, numero_item as "numeroItem", descricao, quantidade::text as quantidade, unidade_medida as "unidadeMedida",
               valor_unitario_estimado::text as "valorUnitario", valor_total_estimado::text as "valorTotal", beneficio, situacao,
               versao_final is not null as retirado
          from pub.edital_itens where edital_id = ${id}::uuid and tipo = 'item' order by numero_item limit 2000`.execute(tx)).rows;
      const arquivos = (await sql`
        select id, tipo, titulo, url_origem as "urlOrigem", coletado_em as "coletadoEm", tamanho::text as tamanho, sha256, tipo_real as "tipoReal",
               status_arquivo as "statusArquivo", motivo, paginas, status_extracao as "statusExtracao",
               arquivo_pai_id as "arquivoPaiId", status_compactado as "statusCompactado", motivo_compactado as "motivoCompactado", retirado_na_versao as "retiradoNaVersao"
          from pub.edital_arquivos where edital_id = ${id}::uuid and (retirado_na_versao is null or sha256 is not null) order by tipo, titulo, retirado_na_versao desc nulls first`.execute(tx)).rows;
      const versoes = (await sql`
        select versao, coletada_em as "coletadaEm", campos_alterados as "camposAlterados"
          from pub.edital_versoes where edital_id = ${id}::uuid order by versao desc`.execute(tx)).rows;
      return { ...e, itens, arquivos, versoes };
    });
    if (!r) throw new NotFoundException();
    return r;
  }

  // Busca no texto extraído: cada resultado aponta o arquivo e a página de origem (Prompt 4.5).
  @Get('editais/:id/trechos')
  trechos(@Req() req: RequisicaoVV, @Param('id', new ParseUUIDPipe()) id: string, @Query() consulta: unknown) {
    const b = validar(buscaSchema, consulta);
    return this.q(req, async (tx) => (await sql`
      select t.id, t.arquivo_id as "arquivoId", a.titulo as "arquivoTitulo", t.pagina, t.origem_extracao as "origemExtracao",
             left(t.texto, 600) as texto
        from pub.trechos t join pub.edital_arquivos a on a.id = t.arquivo_id
       where t.edital_id = ${id}::uuid and a.retirado_na_versao is null and a.status_arquivo <> 'bloqueado' and t.tsv @@ websearch_to_tsquery('pub.pt_unaccent', ${b.q})
       order by ts_rank(t.tsv, websearch_to_tsquery('pub.pt_unaccent', ${b.q})) desc, t.pagina limit 30`.execute(tx)).rows);
  }

  // Download: permissão e arquivo liberado conferidos no banco, que REGISTRA quem baixou; a URL vale 60 s.
  @Post('editais/arquivos/:aid/download')
  @HttpCode(200)
  async baixar(@Req() req: RequisicaoVV, @Param('aid', new ParseUUIDPipe()) aid: string) {
    const r = await this.q(req, async (tx) => {
      const chave = (await sql<{ k: string }>`select pub.registrar_download_edital(${aid}::uuid) as k`.execute(tx)).rows[0]?.k;
      const nome = (await sql<{ n: string | null }>`select titulo as n from pub.edital_arquivos where id = ${aid}::uuid`.execute(tx)).rows[0]?.n;
      return { chave, nome: nome ?? 'edital' };
    });
    if (!r.chave) throw new NotFoundException();
    return { url: await this.s3.urlParaBaixar(r.chave, r.nome), expiraEmSegundos: 60 };
  }

  // Pesquisa manual sob demanda: vira execução `manual` + job; o resultado aparece em Oportunidades.
  @Permissao('editais', 'cadastrar')
  @Post('empresas/:empresa/pesquisas')
  @HttpCode(202)
  async pesquisar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Body() corpo: unknown) {
    const d = validar(pesquisaSchema, corpo);
    const r = await this.q(req, async (tx) => (await sql<{ id: string }>`
      select ops.solicitar_coleta_manual(${empresa}::uuid, ${d.fonte}, ${d.inicio}::date, ${d.fim}::date, ${d.uf ?? null}) as id`.execute(tx)).rows[0]);
    return { execucaoId: r?.id, status: 'enfileirada' };
  }

  @Permissao('editais', 'cadastrar')
  @Post('empresas/:empresa/importacoes')
  @HttpCode(202)
  async importar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Body() corpo: unknown) {
    const d = validar(importacaoSchema, corpo);
    const r = await this.q(req, async (tx) => (await sql<{ id: string }>`
      select priv.solicitar_importacao(${empresa}::uuid, 'url', ${d.url}, null) as id`.execute(tx)).rows[0]);
    return { importacaoId: r?.id, status: 'pendente' };
  }

  @Permissao('editais', 'cadastrar')
  @Post('empresas/:empresa/importacoes/arquivo')
  @HttpCode(202)
  async importarArquivo(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Body() corpo: unknown) {
    const d = validar(importacaoArquivoSchema, corpo);
    const r = await this.q(req, async (tx) => (await sql<{ id: string }>`
      select priv.solicitar_importacao_arquivo(${empresa}::uuid, ${d.documentoId}::uuid, ${d.cnpj}, ${d.orgao}, ${d.uf}, ${d.municipio},
        ${d.numero}, ${d.objeto}, ${d.abertura}::timestamptz, ${d.link ?? null}) as id`.execute(tx)).rows[0]);
    return { importacaoId: r?.id, status: 'pendente' };
  }

  @Permissao('editais', 'visualizar')
  @Get('empresas/:empresa/importacoes')
  importacoes(@Req() req: RequisicaoVV, @Param('empresa') empresa: string) {
    return this.q(req, async (tx) => (await sql`
      select id, tipo, url, status, edital_id as "editalId", erro, created_at as "criadaEm"
        from priv.importacoes where empresa_id = ${empresa}::uuid order by created_at desc limit 50`.execute(tx)).rows);
  }

  // ---- Plataforma (SUPERADMIN): painel de cobertura e falhas (Prompt 4.9). A RLS de ops.* já restringe;
  // o teste explícito devolve 403 em vez de lista vazia que pareceria "tudo bem".
  private async soSuperadmin(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<unknown>) {
    return this.q(req, async (tx) => {
      const ok = (await sql<{ s: boolean }>`select core.is_superadmin() as s`.execute(tx)).rows[0]?.s;
      if (!ok) throw new ForbiddenException();
      return fn(tx);
    });
  }

  // Editais coletados nos últimos 30 dias por plataforma de disputa (host de link_portal = linkSistemaOrigem do PNCP).
  @Get('plataforma/pesquisa/plataformas')
  plataformas(@Req() req: RequisicaoVV) {
    return this.soSuperadmin(req, async (tx) => {
      const linhas = (await sql<{ host: string | null; n: number }>`
        select substring(lower(link_portal) from '^https://([^/:?#]+)') as host, count(*)::int as n
          from pub.editais where primeira_coleta_em > now() - interval '30 days' group by 1`.execute(tx)).rows;
      const soma = new Map<string, number>();
      for (const l of linhas) { const k = classificarPlataforma(l.host); soma.set(k, (soma.get(k) ?? 0) + l.n); }
      const total = [...soma.values()].reduce((a, b) => a + b, 0);
      return [...soma].map(([plataforma, editais]) => ({ plataforma, editais, percentual: Math.round((editais / total) * 1000) / 10 }))
        .sort((a, b) => b.editais - a.editais || a.plataforma.localeCompare(b.plataforma));
    });
  }

  @Get('plataforma/pesquisa/cobertura')
  cobertura(@Req() req: RequisicaoVV) {
    return this.soSuperadmin(req, async (tx) => {
      const fontes = (await sql`
        select f.id, f.slug, f.nome, f.status, f.ativa, f.falhas_consecutivas as "falhasConsecutivas", f.ultimo_sucesso_em as "ultimoSucessoEm",
               f.ultima_pesquisa_em as "ultimaPesquisaEm", f.ultimo_resultado as "ultimoResultado", f.horarios,
               (select count(*)::int from ops.fonte_checagens c where c.fonte_id = f.id and c.em > now() - interval '7 days' and c.ok) as "checagensOk7d",
               (select count(*)::int from ops.fonte_checagens c where c.fonte_id = f.id and c.em > now() - interval '7 days' and not c.ok) as "checagensFalha7d"
          from ops.fontes f order by f.slug`.execute(tx)).rows;
      const execucoes = (await sql`
        select e.id, f.slug as fonte, e.tipo, e.status, e.agendada_para as "agendadaPara", e.iniciada_em as "iniciadaEm", e.concluida_em as "concluidaEm",
               e.processos_encontrados as "processosEncontrados", e.editais_novos as "editaisNovos", e.editais_atualizados as "editaisAtualizados",
               e.itens_pendentes as "itensPendentes", e.erro_tipo as "erroTipo"
          from ops.execucoes e join ops.fontes f on f.id = e.fonte_id order by e.agendada_para desc limit 50`.execute(tx)).rows;
      const totais = (await sql`
        select (select count(*)::int from pub.editais) as editais,
               (select count(*)::int from pub.edital_itens where tipo = 'item') as itens,
               (select count(*)::int from pub.edital_arquivos) as arquivos,
               (select count(*)::int from pub.edital_arquivos where status_arquivo = 'liberado') as "arquivosLiberados",
               (select count(*)::int from pub.edital_arquivos where status_arquivo in ('pendente', 'quarentena')) as "arquivosPendentes",
               (select count(*)::int from pub.edital_arquivos where status_arquivo in ('bloqueado', 'grande_demais', 'falhou')) as "arquivosComProblema",
               (select count(*)::int from pub.edital_arquivos where status_extracao in ('ok', 'ocr', 'parcial')) as "arquivosProcessados",
               (select count(*)::int from pub.trechos) as trechos`.execute(tx)).rows[0];
      const cobertura = (await sql`
        select a.mes_referencia::text as mes, count(*)::int as total, count(r.encontrado)::int as apurados,
               count(*) filter (where r.encontrado)::int as encontrados
          from ops.amostra_cobertura a
          left join lateral (select encontrado from ops.cobertura_resultados x where x.amostra_id = a.id order by x.apurado_em desc limit 1) r on true
         group by a.mes_referencia order by a.mes_referencia desc limit 12`.execute(tx)).rows;
      return { fontes, execucoes, totais, cobertura, amostraMedida: cobertura.length > 0 };
    });
  }

  // Amostra do mês com a última apuração de cada edital (sem `mes`, o mais recente). Só SUPERADMIN.
  @Get('plataforma/pesquisa/amostra')
  amostra(@Req() req: RequisicaoVV, @Query() consulta: unknown) {
    const f = validar(apuracaoSchema.partial(), consulta);
    return this.soSuperadmin(req, async (tx) => {
      const meses = (await sql<{ mes: string }>`select distinct mes_referencia::text as mes from ops.amostra_cobertura order by 1 desc`.execute(tx)).rows.map((m) => m.mes);
      const mes = f.mes ?? meses[0] ?? null;
      const itens = (await sql`
        select a.id, a.referencia, a.uf, a.orgao_nome as "orgaoNome", a.data_publicacao::text as "dataPublicacao",
               r.id as "resultadoId", r.encontrado, r.apurado_em as "apuradoEm", r.edital_id as "editalId", r.causa, r.causa_detalhe as "causaDetalhe"
          from ops.amostra_cobertura a
          left join lateral (select * from ops.cobertura_resultados x where x.amostra_id = a.id order by x.apurado_em desc, x.id desc limit 1) r on true
         where a.mes_referencia = ${mes}::date order by a.orgao_nome nulls last, a.referencia limit 2000`.execute(tx)).rows;
      return { meses: mes && !meses.includes(mes) ? [mes, ...meses] : meses, mes, itens };
    });
  }

  // Por que um edital da amostra não foi encontrado: quem classifica é uma pessoa.
  @Post('plataforma/pesquisa/cobertura/resultados/:id/causa')
  @HttpCode(204)
  async classificarCausa(@Req() req: RequisicaoVV, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(causaSchema, corpo);
    await this.soSuperadmin(req, async (tx) => {
      const r = await sql`update ops.cobertura_resultados set causa = ${d.causa}, causa_detalhe = ${d.detalhe || null} where id = ${id}::uuid and not encontrado`.execute(tx);
      if (!r.numAffectedRows) throw new NotFoundException();
    });
  }

  // Amostra de referência (Prompt 4.10): editais reais de PR e SC levantados pela operação. Só SUPERADMIN.
  @Post('plataforma/pesquisa/amostra')
  @HttpCode(201)
  cadastrarAmostra(@Req() req: RequisicaoVV, @Body() corpo: unknown) {
    const d = validar(amostraSchema, corpo);
    return this.soSuperadmin(req, async (tx) => {
      let cadastrados = 0;
      for (const i of d.itens) {
        const r = await sql`insert into ops.amostra_cobertura (referencia, uf, orgao_nome, objeto_resumo, data_publicacao, levantado_por, mes_referencia)
          values (${i.referencia}, ${i.uf}, ${i.orgaoNome ?? null}, ${i.objetoResumo ?? null}, ${i.dataPublicacao ?? null}::date, ${i.levantadoPor ?? null}, ${d.mes}::date)
          on conflict (mes_referencia, referencia) do nothing`.execute(tx);
        cadastrados += Number(r.numAffectedRows ?? 0);
      }
      return { cadastrados, repetidos: d.itens.length - cadastrados };
    });
  }

  @Post('plataforma/pesquisa/cobertura/apurar')
  @HttpCode(202)
  apurar(@Req() req: RequisicaoVV, @Body() corpo: unknown) {
    const d = validar(apuracaoSchema, corpo);
    return this.soSuperadmin(req, async (tx) => {
      await sql`select ops.solicitar_apuracao(${d.mes}::date)`.execute(tx);
      return { status: 'enfileirada' };
    });
  }
}
