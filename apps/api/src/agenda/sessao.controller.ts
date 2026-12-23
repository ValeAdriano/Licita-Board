import { Body, Controller, Get, HttpCode, NotFoundException, Param, ParseUUIDPipe, Post, Req } from '@nestjs/common';
import { type Transaction, sql } from 'kysely';
import { z } from 'zod';
import { type RequisicaoVV, dadosDe, sessaoDe, validar } from '../auth/requisicao.js';
import { Permissao } from '../auth/sessao.guard.js';
import { ContextoService } from '../db/contexto.service.js';
import type { Database } from '../db/db.module.js';

const dados = {
  ocorridoEm: z.iso.datetime({ offset: true }).nullable().optional(), participacaoId: z.uuid().nullable().optional(), duracaoMin: z.number().int().min(1).max(1440).nullable().optional(),
  classificacao: z.number().int().min(1).max(999).nullable().optional(), arrematanteCnpj: z.string().trim().max(20).nullable().optional(), arrematanteNome: z.string().trim().max(200).nullable().optional(),
  observacao: z.string().trim().max(500).nullable().optional(),
};
const corrigirSchema = z.object(dados).strict();
const marcoSchema = z.object({
  marco: z.enum(['sessao_aberta', 'lances_encerrados', 'arrematante_definido', 'habilitacao_em_julgamento', 'prazo_intencao_aberto', 'intencao_manifestada', 'sessao_suspensa', 'sessao_encerrada']), ...dados,
  prazoId: z.uuid().nullable().optional(), // qual prazo a "intenção manifestada" encerra
}).strict();

// Modo sessão (spec 09 §6): a pessoa registra o que acontece no portal e o sistema avisa quem decide o recurso. Nenhuma rota daqui acessa o
// portal, dá lance ou manifesta intenção (regra 17).
@Controller('empresas/:empresa')
export class SessaoController {
  constructor(private readonly contexto: ContextoService) {}

  private q<T>(req: RequisicaoVV, fn: (tx: Transaction<Database>) => Promise<T>): Promise<T> {
    return this.contexto.comContexto(dadosDe(req, sessaoDe(req).token), fn);
  }

  @Permissao('agenda', 'visualizar')
  @Get('acompanhamentos/:id/sessao')
  async sessao(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string) {
    const r = await this.q(req, async (tx) => {
      const a = (await sql<{ podeMotivos: boolean; podePiso: boolean }>`
        select a.id, g.razao_social as orgao, e.numero_edital as "numeroEdital", a.portal, a.link_disputa as "linkDisputa", a.data_abertura as "dataAbertura", a.abertura_confirmada as "aberturaConfirmada",
               now() as agora, priv.sessao_atual(${empresa}::uuid, a.id) is not null as aberta,
               core.has_permission(${empresa}::uuid, 'juridico', 'visualizar') as "podeMotivos", priv.pode_ver_piso(${empresa}::uuid) as "podePiso"
          from priv.acompanhamentos a join pub.editais e on e.id = a.edital_id join pub.orgaos g on g.id = e.orgao_id
         where a.id = ${id}::uuid and a.empresa_id = ${empresa}::uuid and a.deleted_at is null
           and not exists (select 1 from core.vinculos v where v.empresa_id = a.empresa_id and v.usuario_id = core.usuario_atual() and v.deleted_at is null and v.papel = 'CLIENTE')`.execute(tx)).rows[0];
      if (!a) return null;
      const { podeMotivos, podePiso, ...cabecalho } = a;
      const marcos = (await sql`
        select m.id, m.marco, m.ocorrido_em as "ocorridoEm", m.duracao_min as "duracaoMin", m.prazo_fim as fim, m.participacao_id as "participacaoId", m.classificacao, m.arrematante_cnpj as "arrematanteCnpj",
               m.arrematante_nome as "arrematanteNome", m.observacao, u.nome as quem, m.ocorrido_em > now() - interval '24 hours' as recente,
               exists (select 1 from priv.sessao_marcos s where s.substitui_id = m.id) as corrigido
          from priv.sessao_marcos m left join core.usuarios u on u.id = m.created_by
         where m.acompanhamento_id = ${id}::uuid and m.empresa_id = ${empresa}::uuid order by m.ocorrido_em desc, m.created_at desc limit 200`.execute(tx)).rows;
      const evento = (await sql<{ status: string }>`
        select id, status, regra_validada as "regraValidada" from priv.agenda_eventos
         where acompanhamento_id = ${id}::uuid and empresa_id = ${empresa}::uuid and tipo = 'intencao_recurso'`.execute(tx)).rows[0] ?? null;
      // concluído pela agenda ou aqui: nada a decidir, mesmo que o relógio de um prazo ainda corra
      const prazos = evento && !['protocolado', 'respondido', 'dispensado'].includes(evento.status) ? (await sql`
        select id, participacao_id as "participacaoId", ocorrido_em as "abertoEm", duracao_min as "duracaoMin", fim from priv.prazos_intencao(${empresa}::uuid, ${id}::uuid)`.execute(tx)).rows : [];
      const itens = (await sql`
        select pa.id as "participacaoId", i.numero_item as "numeroItem", left(i.descricao, 200) as item
          from priv.participacoes pa join pub.edital_itens i on i.id = pa.item_id
         where pa.acompanhamento_id = ${id}::uuid and pa.empresa_id = ${empresa}::uuid and pa.deleted_at is null order by i.numero_item limit 200`.execute(tx)).rows;
      // só o que já foi registrado no parecer, com prova: nada é gerado na hora pela IA (spec 09 §6.11, 4a)
      const motivos = podeMotivos ? (await sql`
        select pr.participacao_id as "participacaoId", pr.recomendacao, pr.recomendacao_justificativa as justificativa,
               coalesce((select jsonb_agg(jsonb_build_object('descricao', x.descricao, 'classificacao', x.classificacao, 'prova', x.prova, 'citacao', x.citacao)) from (
                 select ac.descricao, ac.classificacao, ac.prova, case when ac.concorrente_confere then ac.citacao_concorrente end as citacao from priv.parecer_achados ac
                  where ac.parecer_id = pr.id and ac.classificacao in ('forte', 'moderada') and (ac.prova is not null or ac.concorrente_confere)
                  order by ac.classificacao = 'forte' desc, ac.ordem limit 5) x), '[]') as achados
          from priv.pareceres_recursais pr join priv.participacoes pa on pa.id = pr.participacao_id
         where pa.acompanhamento_id = ${id}::uuid and pr.empresa_id = ${empresa}::uuid and pa.deleted_at is null`.execute(tx)).rows : null;
      const pisos = podePiso ? (await sql`
        select pa.id as "participacaoId", x.piso_unit::text as piso, x.piso_total::text as "pisoTotal", x.base
          from priv.participacoes pa cross join lateral priv.piso_autorizado(${empresa}::uuid, pa.id) x
         where pa.acompanhamento_id = ${id}::uuid and pa.empresa_id = ${empresa}::uuid and pa.deleted_at is null`.execute(tx)).rows : null;
      return { ...cabecalho, marcos: marcos, prazos, evento, itens, motivos, pisos };
    });
    if (!r) throw new NotFoundException();
    return r;
  }

  @Permissao('agenda', 'editar')
  @Post('acompanhamentos/:id/sessao/marcos')
  @HttpCode(201)
  async marcar(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const { marco, prazoId, ...d } = validar(marcoSchema, corpo);
    return this.gravar(req, empresa, { acompanhamento: id, marco, substitui: null, prazo: prazoId ?? null }, d);
  }

  // Corrigir cria um marco novo no lugar do anterior, que continua no histórico.
  @Permissao('agenda', 'editar')
  @Post('sessao/marcos/:id/corrigir')
  @HttpCode(201)
  async corrigir(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    return this.gravar(req, empresa, { acompanhamento: null, marco: null, substitui: id, prazo: null }, validar(corrigirSchema, corpo));
  }

  private async gravar(req: RequisicaoVV, empresa: string, alvo: { acompanhamento: string | null; marco: string | null; substitui: string | null; prazo: string | null }, d: z.infer<typeof corrigirSchema>) {
    const r = await this.q(req, (tx) => sql<{ id: string }>`
      select priv.registrar_marco_sessao(${empresa}::uuid, ${alvo.acompanhamento}::uuid, ${alvo.marco}, ${d.ocorridoEm ?? null}::timestamptz, ${d.participacaoId ?? null}::uuid, ${d.duracaoMin ?? null}::int,
        ${d.classificacao ?? null}::int, ${d.arrematanteCnpj ?? null}, ${d.arrematanteNome ?? null}, ${d.observacao ?? null}, ${alvo.substitui}::uuid, ${alvo.prazo}::uuid) as id`.execute(tx));
    return { id: r.rows[0]?.id };
  }

  @Permissao('juridico', 'elaborar_peca')
  @Post('acompanhamentos/:id/sessao/nao-recorrer')
  @HttpCode(204)
  async naoRecorrer(@Req() req: RequisicaoVV, @Param('empresa') empresa: string, @Param('id', new ParseUUIDPipe()) id: string, @Body() corpo: unknown) {
    const d = validar(z.object({ justificativa: z.string().trim().min(10).max(1000), prazoId: z.uuid().nullable().optional() }).strict(), corpo);
    await this.q(req, (tx) => sql`select priv.descartar_intencao(${empresa}::uuid, ${id}::uuid, ${d.justificativa}, ${d.prazoId ?? null}::uuid)`.execute(tx));
  }
}
