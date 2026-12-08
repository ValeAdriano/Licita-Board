import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, cnpjFicticio, criarEmpresa, criarUsuario, ipNovo, lembrarMfa, SENHA, servidor, stepUp, subirApp, totpDaUri, vincular } from './apoio.js';

// Assinatura de calendário (Q-52, spec fase-13 §5.1): step-up na emissão, feed público com 404 uniforme, rotação, revogação, A x B e limite.
describe('calendário assinado: fluxo e A x B', () => {
  let app: INestApplication;
  const http = () => request.agent(servidor(app)).set('X-Forwarded-For', ipNovo());
  const bearer = (t: string) => ({ Authorization: `Bearer ${t}` });
  async function entrar(email: string): Promise<string> {
    const login = await http().post('/auth/login').send({ email, senha: SENHA, plataforma: 'ios' }).expect(200);
    const t0 = (login.body as { token: string }).token;
    const cad = await http().post('/auth/mfa/cadastrar').set(bearer(t0)).send({ senha: SENHA }).expect(200);
    const uri = (cad.body as { uri: string }).uri;
    const conf = await http().post('/auth/mfa/confirmar').set(bearer(t0)).send({ codigo: totpDaUri(uri) }).expect(200);
    await admin.query(`update core.fatores_mfa set verificado_em = now() - interval '2 days' where usuario_id = (select id from core.usuarios where email = $1)`, [email]);
    const token = (conf.body as { token: string }).token;
    lembrarMfa(token, email, uri);
    return token;
  }
  const tokenDe = (url: string) => /\/api\/calendario\/([A-Za-z0-9_-]{43})\.ics$/.exec(url)?.[1] ?? '';
  const feed = (token: string) => http().get(`/calendario/${token}.ics`);

  let empA: string; let empB: string; let a: string; let b: string; let semPerm: string; let outro: string; let emailOutro: string; let evento: string;

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Cal A'); empB = await criarEmpresa('Cal B');
    emailOutro = await criarUsuario('cal-o');
    const [eA, eB, eS] = await Promise.all([criarUsuario('cal-a'), criarUsuario('cal-b'), criarUsuario('cal-s')]);
    await vincular(eA, empA); await vincular(eB, empB); await vincular(eS, empA, 'OPERADOR', ['editais:visualizar']);
    await vincular(emailOutro, empA, 'OPERADOR', ['agenda:visualizar']);
    [a, b, semPerm, outro] = await Promise.all([entrar(eA), entrar(eB), entrar(eS), entrar(emailOutro)]);
    const fonte = (await admin.query<{ id: string }>(`select id from ops.fontes where slug = 'pncp'`)).rows[0]?.id;
    const orgao = (await admin.query<{ id: string }>(`insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values ($1, 'Órgão Sigiloso Cal', 'PR', '4106902') returning id`, [cnpjFicticio()])).rows[0]?.id;
    const edital = (await admin.query<{ id: string }>(
      `insert into pub.editais (fonte_id, id_externo, orgao_id, objeto, hash_conteudo) values ($1, $2, $3, 'Objeto Sigiloso Cal', repeat('c', 64)) returning id`,
      [fonte, `CAL-${crypto.randomUUID()}`, orgao])).rows[0]?.id;
    const acomp = (await admin.query<{ id: string }>(`insert into priv.acompanhamentos (empresa_id, edital_id) values ($1, $2) returning id`, [empA, edital])).rows[0]?.id;
    evento = (await admin.query<{ id: string }>(
      `insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, data_limite_legal) values ($1, $2, 'impugnacao', now() + interval '7 days') returning id`, [empA, acomp])).rows[0]?.id ?? '';
  });
  afterAll(async () => {
    await app.close();
  });

  let urlA = '';
  it('criar exige step-up (403) e só então devolve a URL, uma vez; o estado nunca traz o token', async () => {
    await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).send({}).expect(403);
    const su = await stepUp(app, a, 'calendario_assinatura'); a = su.token;
    const r = await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).send({ stepUp: su.id }).expect(201);
    urlA = (r.body as { url: string }).url;
    expect(tokenDe(urlA)).toHaveLength(43);
    const e = await http().get(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).expect(200);
    expect(e.body).toMatchObject({ ativa: true });
    expect(JSON.stringify(e.body)).not.toContain(tokenDe(urlA));
    const hash = (await admin.query<{ ok: boolean }>(`select exists (select 1 from priv.calendario_assinaturas where empresa_id = $1 and revogado_em is null) as ok`, [empA])).rows[0]?.ok;
    expect(hash).toBe(true);
  });

  it('o feed é público, com cabeçalhos certos, sem dado sensível, ETag e 304', async () => {
    const r = await feed(tokenDe(urlA)).expect(200);
    expect(r.headers['content-type']).toContain('text/calendar; charset=utf-8');
    expect(r.headers['cache-control']).toBe('private, no-store');
    expect(r.headers['referrer-policy']).toBe('no-referrer');
    expect(r.headers['x-robots-tag']).toBe('noindex');
    expect(r.text).toContain(`UID:${evento}@vv-licitacoes`);
    expect(r.text).not.toMatch(/Sigiloso|Órgão|Objeto/);
    await http().get(`/calendario/${tokenDe(urlA)}.ics`).set('If-None-Match', String(r.headers.etag)).expect(304);
  });

  it('malformado, desconhecido e revogado dão o mesmo 404 de corpo vazio', async () => {
    const a1 = await feed('curto').expect(404);
    const a2 = await feed('A'.repeat(43)).expect(404);
    expect(a1.text).toBe('');
    expect(a2.text).toBe('');
    expect(a2.headers['content-type']).toBe(a1.headers['content-type']);
  });

  it('rotacionar derruba o link antigo e vale o novo', async () => {
    const su = await stepUp(app, a, 'calendario_assinatura'); a = su.token;
    const r = await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).send({ stepUp: su.id }).expect(201);
    const novo = (r.body as { url: string }).url;
    await feed(tokenDe(urlA)).expect(404);
    await feed(tokenDe(novo)).expect(200);
    urlA = novo;
  });

  it('A x B: B não vê, não cria nem revoga na empresa de A; o feed de B não traz A', async () => {
    await http().get(`/empresas/${empA}/calendario/assinatura`).set(bearer(b)).expect(404);
    await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(b)).send({}).expect(404);
    await http().delete(`/empresas/${empA}/calendario/assinatura`).set(bearer(b)).expect(404);
    const su = await stepUp(app, b, 'calendario_assinatura'); b = su.token;
    const r = await http().post(`/empresas/${empB}/calendario/assinatura`).set(bearer(b)).send({ stepUp: su.id }).expect(201);
    const f = await feed(tokenDe((r.body as { url: string }).url)).expect(200);
    expect(f.text).not.toContain(evento);
    expect(f.text).not.toContain('BEGIN:VEVENT');
    await feed(tokenDe(urlA)).expect(200); // a de A segue valendo
  });

  it('sem agenda/visualizar não cria (404) e a perda de vínculo derruba o link na consulta seguinte', async () => {
    await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(semPerm)).send({}).expect(404);
    const su = await stepUp(app, outro, 'calendario_assinatura'); outro = su.token;
    const r = await http().post(`/empresas/${empA}/calendario/assinatura`).set(bearer(outro)).send({ stepUp: su.id }).expect(201);
    const url = (r.body as { url: string }).url;
    await feed(tokenDe(url)).expect(200); // entra no cache: a validade é conferida a cada pedido
    await admin.query(`update core.vinculos set ativo = false where usuario_id = (select id from core.usuarios where email = $1)`, [emailOutro]);
    await feed(tokenDe(url)).expect(404);
    await admin.query(`update core.vinculos set ativo = true where usuario_id = (select id from core.usuarios where email = $1)`, [emailOutro]);
    await feed(tokenDe(url)).expect(404); // reativar não ressuscita
  });

  it('revogar é imediato (204) e o feed vira 404', async () => {
    await http().delete(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).expect(204);
    await feed(tokenDe(urlA)).expect(404);
    expect((await http().get(`/empresas/${empA}/calendario/assinatura`).set(bearer(a)).expect(200)).body).toEqual({ ativa: false });
  });

  it('o 61º pedido no minuto, do mesmo IP, recebe 429', async () => {
    const ip = ipNovo();
    for (let i = 0; i < 60; i++) await request(servidor(app)).get('/calendario/curto.ics').set('X-Forwarded-For', ip).expect(404);
    await request(servidor(app)).get('/calendario/curto.ics').set('X-Forwarded-For', ip).expect(429);
  });
});
