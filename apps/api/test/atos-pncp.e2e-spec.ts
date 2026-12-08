import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, cnpjFicticio, criarEmpresa, criarUsuario, ipNovo, SENHA, servidor, subirApp, totpDaUri, vincular } from './apoio.js';

// Atos do PNCP (spec fase-13 §4.1): propostas de evento só viram evento com confirmação; A x B nos dois sentidos.
describe('atos do PNCP: propostas na agenda e A x B', () => {
  let app: INestApplication;
  const http = () => request.agent(servidor(app)).set('X-Forwarded-For', ipNovo());
  const bearer = (t: string) => ({ Authorization: `Bearer ${t}` });
  async function entrar(email: string): Promise<string> {
    const login = await http().post('/auth/login').send({ email, senha: SENHA, plataforma: 'ios' }).expect(200);
    const t0 = (login.body as { token: string }).token;
    const cad = await http().post('/auth/mfa/cadastrar').set(bearer(t0)).send({ senha: SENHA }).expect(200);
    const conf = await http().post('/auth/mfa/confirmar').set(bearer(t0)).send({ codigo: totpDaUri((cad.body as { uri: string }).uri) }).expect(200);
    await admin.query(`update core.fatores_mfa set verificado_em = now() - interval '2 days' where usuario_id = (select id from core.usuarios where email = $1)`, [email]);
    return (conf.body as { token: string }).token;
  }

  let empA: string; let empB: string; let a: string; let b: string; let leitor: string; let sem: string;
  let usuarioA = ''; let acA: string; let acA2: string; let acB: string;
  let pA: string; let pA2: string; let pA3: string; let pB: string;

  async function acompanhamento(emp: string, edital: string): Promise<string> {
    return (await admin.query<{ id: string }>(`insert into priv.acompanhamentos (empresa_id, edital_id) values ($1, $2) returning id`, [emp, edital])).rows[0]?.id ?? '';
  }
  async function proposta(emp: string, ac: string, ext: string): Promise<string> {
    const dp = (await admin.query<{ id: string }>(
      `insert into priv.documentos_posteriores (empresa_id, acompanhamento_id, tipo, subtipo, data_ato, link_publico, observacao, origem, id_externo, hash_conteudo, confianca)
       values ($1, $2, 'decisao', 'recurso', current_date, 'https://pncp.gov.br/app/x', 'Ato de teste', 'pncp', $3, repeat('a', 64), 'provavel') returning id`, [emp, ac, ext])).rows[0]?.id;
    return (await admin.query<{ id: string }>(`insert into priv.agenda_propostas (empresa_id, acompanhamento_id, documento_posterior_id, data_base) values ($1, $2, $3, current_date) returning id`, [emp, ac, dp])).rows[0]?.id ?? '';
  }

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Atos A'); empB = await criarEmpresa('Atos B');
    const [eA, eB, eL, eS] = await Promise.all([criarUsuario('at-a'), criarUsuario('at-b'), criarUsuario('at-l'), criarUsuario('at-s')]);
    usuarioA = (await admin.query<{ id: string }>(`select id from core.usuarios where email = $1`, [eA])).rows[0]?.id ?? '';
    await vincular(eA, empA); await vincular(eB, empB);
    await vincular(eL, empA, 'OPERADOR', ['agenda:visualizar', 'relatorios:visualizar']); // vê, não confirma
    await vincular(eS, empA, 'OPERADOR', ['empresas:visualizar']); // sem agenda
    [a, b, leitor, sem] = await Promise.all([entrar(eA), entrar(eB), entrar(eL), entrar(eS)]);
    const fonte = (await admin.query<{ id: string }>(`select id from ops.fontes where slug = 'pncp'`)).rows[0]?.id;
    const orgao = (await admin.query<{ id: string }>(`insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values ($1, 'Prefeitura Atos', 'PR', '4106902') returning id`, [cnpjFicticio()])).rows[0]?.id;
    const edital = (await admin.query<{ id: string }>(`insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo) values ($1, $2, $3, '5/2026', 'Objeto', repeat('5', 64)) returning id`, [fonte, `AT-${crypto.randomUUID()}`, orgao])).rows[0]?.id;
    acA = await acompanhamento(empA, edital ?? ''); acB = await acompanhamento(empB, edital ?? '');
    const edital2 = (await admin.query<{ id: string }>(`insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo) values ($1, $2, $3, '6/2026', 'Objeto', repeat('6', 64)) returning id`, [fonte, `AT-${crypto.randomUUID()}`, orgao])).rows[0]?.id;
    acA2 = await acompanhamento(empA, edital2 ?? '');
    [pA, pA2, pA3, pB] = [await proposta(empA, acA, 'ext-1'), await proposta(empA, acA, 'ext-2'), await proposta(empA, acA, 'ext-3'), await proposta(empB, acB, 'ext-4')];
  });
  afterAll(async () => {
    await app.close();
  });

  const base = (emp: string, ac: string, p = '') => `/empresas/${emp}/acompanhamentos/${ac}/propostas-agenda${p}`;
  const corpo = { tipo: 'intencao_recurso', data: new Date(Date.now() + 86_400_000).toISOString(), justificativa: 'Prazo conferido no edital' };

  it('listagem: cada empresa vê só as suas, com os dados do ato; sem agenda 404', async () => {
    const r = (await http().get(`${base(empA, acA)}?status=pendente`).set(bearer(leitor)).expect(200)).body as { id: string; confianca: string; linkPublico: string; tipo: string }[];
    expect(r.map((x) => x.id).sort()).toEqual([pA, pA2, pA3].sort());
    expect([r[0]?.confianca, r[0]?.tipo]).toEqual(['provavel', 'decisao']);
    expect(((await http().get(base(empB, acB)).set(bearer(b)).expect(200)).body as { id: string }[]).map((x) => x.id)).toEqual([pB]);
    await http().get(base(empA, acA)).set(bearer(b)).expect(404);
    await http().get(base(empB, acB)).set(bearer(a)).expect(404);
    await http().get(base(empA, acB)).set(bearer(a)).expect(404); // acompanhamento de outra empresa
    await http().get(base(empA, acA)).set(bearer(sem)).expect(404);
  });

  it('confirmar e descartar: A x B nos dois sentidos, id da rota que não bate e sem agenda/editar dão 404', async () => {
    for (const rota of ['confirmar', 'descartar']) {
      await http().post(base(empA, acA, `/${pB}/${rota}`)).set(bearer(a)).send(corpo).expect(404); // proposta de B na rota de A
      await http().post(base(empB, acB, `/${pA}/${rota}`)).set(bearer(b)).send(corpo).expect(404); // proposta de A na rota de B
      await http().post(base(empA, acA, `/${pA}/${rota}`)).set(bearer(b)).send(corpo).expect(404); // B na rota de A
      await http().post(base(empA, acA2, `/${pA}/${rota}`)).set(bearer(a)).send(corpo).expect(404); // outro acompanhamento da mesma empresa
      await http().post(base(empA, acA, `/${pA}/${rota}`)).set(bearer(leitor)).send(corpo).expect(404); // só visualizar
    }
    expect((await admin.query(`select 1 from priv.agenda_propostas where status <> 'pendente' and empresa_id in ($1, $2)`, [empA, empB])).rowCount).toBe(0);
  });

  it('confirmar: justificativa curta e corpo inválido 400; cria evento provisório manual; já decidida 400', async () => {
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send({ ...corpo, justificativa: 'curta' }).expect(400);
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send({ ...corpo, tipo: 'impugnacao' }).expect(400);
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send({ ...corpo, extra: 1 }).expect(400);
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send({ ...corpo, data: '2000-01-01T00:00:00Z' }).expect(400); // antes do ato
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send({ ...corpo, data: new Date(Date.now() + 3 * 366 * 86_400_000).toISOString() }).expect(400); // > 2 anos
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(sem)).send(corpo).expect(404); // sem agenda
    const r = await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send(corpo).expect(200);
    const ev = (r.body as { eventoId: string }).eventoId;
    const e = (await admin.query<{ tipo: string; provisorio: boolean; origem_prazo: string }>(`select tipo, provisorio, origem_prazo from priv.agenda_eventos where id = $1`, [ev])).rows[0];
    expect(e).toEqual({ tipo: 'intencao_recurso', provisorio: true, origem_prazo: 'manual' });
    await http().post(base(empA, acA, `/${pA}/confirmar`)).set(bearer(a)).send(corpo).expect(400); // já decidida
    await http().post(base(empA, acA, `/${pA}/descartar`)).set(bearer(a)).expect(400);
  });

  it('descartar: 204, não cria evento e some da lista de pendentes', async () => {
    await http().post(base(empA, acA, `/${pA2}/descartar`)).set(bearer(a)).expect(204);
    expect((await admin.query(`select 1 from priv.agenda_propostas where id = $1 and status = 'descartada' and agenda_evento_id is null`, [pA2])).rowCount).toBe(1);
    const r = (await http().get(`${base(empA, acA)}?status=pendente`).set(bearer(a)).expect(200)).body as { id: string }[];
    expect(r.map((x) => x.id)).toEqual([pA3]);
  });

  it('central de trabalho: pendência só para quem tem agenda/visualizar, e só da própria empresa', async () => {
    type T = { itens: { id: string; titulo: string }[] };
    const tarefa = async (emp: string, t: string): Promise<string | undefined> => ((await http().get(`/empresas/${emp}/tarefas`).set(bearer(t)).expect(200)).body as T).itens.find((i) => i.id === 'atos-pncp')?.titulo;
    const pendentes = async (emp: string): Promise<number> => (await admin.query<{ n: number }>(`select count(*)::int as n from priv.agenda_propostas where empresa_id = $1 and status = 'pendente'`, [emp])).rows[0]?.n ?? 0;
    const nA = await pendentes(empA); const nB = await pendentes(empB);
    expect(nA).toBeGreaterThan(0);
    expect(await tarefa(empA, leitor)).toMatch(new RegExp(`^${String(nA)} ato`));
    expect(await tarefa(empB, b)).toMatch(new RegExp(`^${String(nB)} ato`));
    await admin.query(`update priv.agenda_propostas set status = 'descartada', decidido_por = $2, decidido_em = now() where empresa_id = $1 and status = 'pendente'`, [empA, usuarioA]);
    expect(await tarefa(empA, a)).toBeUndefined();
    expect(await tarefa(empB, b)).toBeDefined();
  });
});
