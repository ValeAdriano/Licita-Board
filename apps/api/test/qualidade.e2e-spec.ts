import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, criarEmpresa, criarUsuario, ipNovo, SENHA, servidor, subirApp, totpDaUri, vincular } from './apoio.js';

// A x B da auditoria de qualidade (spec fase-13 §3): achado de uma empresa é invisível para a outra; resolver de outra empresa = 404;
// achado de plataforma só do SUPERADMIN (403 para os demais).
describe('A x B: qualidade dos dados', () => {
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
  let empA: string; let empB: string; let empC: string; let ac: string; let semRel: string; let a: string; let b: string; let leitor: string; let sup: string;
  let achA: string; let achB: string; let achP: string; let rodada: string;
  const novo = async (emp: string | null, reg: string, grav = 'alta'): Promise<string> => (await admin.query<{ id: string }>(
    `insert into ops.qualidade_achados (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id) values ($1, 'teste_axb', $2, $3, 'priv.teste', $4) returning id`,
    [rodada, grav, emp, reg])).rows[0]?.id ?? '';

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Qualidade A'); empB = await criarEmpresa('Qualidade B');
    empC = await criarEmpresa('Qualidade C');
    const [eA, eB, eL, eS] = await Promise.all([criarUsuario('q-a'), criarUsuario('q-b'), criarUsuario('q-l'), criarUsuario('q-s')]);
    const [eAC, eN] = [await criarUsuario('q-ac'), await criarUsuario('q-n')]; // Argon2 limita criações simultâneas
    await vincular(eAC, empA); await vincular(eAC, empC); // mesma pessoa em A e C
    await vincular(eN, empA, 'OPERADOR', ['empresas:visualizar']); // sem relatorios
    await vincular(eA, empA); await vincular(eB, empB);
    await vincular(eL, empA, 'OPERADOR', ['relatorios:visualizar']); // lê, não resolve
    await admin.query('update core.usuarios set superadmin = true where email = $1', [eS]);
    [a, b, leitor, sup] = await Promise.all([entrar(eA), entrar(eB), entrar(eL), entrar(eS)]);
    ac = await entrar(eAC); semRel = await entrar(eN);
    rodada = (await admin.query<{ id: string }>(`insert into ops.qualidade_rodadas (versao_regras, concluida_em) values ('teste', now()) returning id`)).rows[0]?.id ?? '';
    [achA, achB, achP] = [await novo(empA, 'a1'), await novo(empB, 'b1'), await novo(null, 'p1')];
  });
  afterAll(async () => {
    await admin.query('delete from ops.qualidade_achados where rodada_id = $1', [rodada]);
    await admin.query('delete from ops.qualidade_rodadas where id = $1', [rodada]);
    await app.close();
  });

  const ids = (r: { body: unknown }): string[] => (r.body as { id: string }[]).map((x) => x.id);

  it('cada empresa só vê os próprios achados', async () => {
    expect(ids(await http().get(`/empresas/${empA}/qualidade/achados`).set(bearer(a)).expect(200))).toEqual([achA]);
    expect(ids(await http().get(`/empresas/${empB}/qualidade/achados`).set(bearer(b)).expect(200))).toEqual([achB]);
    await http().get(`/empresas/${empA}/qualidade/achados`).set(bearer(b)).expect(404);
    await http().get(`/empresas/${empB}/qualidade/achados`).set(bearer(a)).expect(404);
  });

  it('resolver: outra empresa e achado de plataforma dão 404; sem relatorios/editar 404; dono resolve uma vez', async () => {
    await http().post(`/empresas/${empA}/qualidade/achados/${achB}/resolver`).set(bearer(a)).send({}).expect(404);
    await http().post(`/empresas/${empA}/qualidade/achados/${achA}/resolver`).set(bearer(b)).send({}).expect(404); // B na rota de A
    await http().post(`/empresas/${empB}/qualidade/achados/${achA}/resolver`).set(bearer(b)).send({}).expect(404); // B na rota de B, achado de A
    const achC = await novo(empC, 'c1');
    await http().post(`/empresas/${empA}/qualidade/achados/${achC}/resolver`).set(bearer(ac)).send({}).expect(404); // achado de C pela URL de A
    await http().post(`/empresas/${empA}/qualidade/achados/${achP}/resolver`).set(bearer(a)).send({}).expect(404);
    await http().post(`/empresas/${empA}/qualidade/achados/${achA}/resolver`).set(bearer(leitor)).send({}).expect(404);
    await http().post(`/empresas/${empA}/qualidade/achados/${achA}/resolver`).set(bearer(a)).send({ nota: 'x'.repeat(501) }).expect(400);
    await http().post(`/empresas/${empA}/qualidade/achados/${achA}/resolver`).set(bearer(a)).send({ nota: 'corrigido' }).expect(204);
    await http().post(`/empresas/${empA}/qualidade/achados/${achA}/resolver`).set(bearer(a)).send({}).expect(400);
    expect(ids(await http().get(`/empresas/${empA}/qualidade/achados`).set(bearer(a)).expect(200))).toEqual([]);
    expect(ids(await http().get(`/empresas/${empA}/qualidade/achados?abertos=0`).set(bearer(a)).expect(200))).toEqual([achA]);
    expect(ids(await http().get(`/empresas/${empB}/qualidade/achados`).set(bearer(b)).expect(200))).toEqual([achB]); // B intacto
  });

  it('plataforma: só SUPERADMIN lê e resolve', async () => {
    await http().get('/plataforma/qualidade').set(bearer(a)).expect(403);
    await http().post(`/plataforma/qualidade/achados/${achP}/resolver`).set(bearer(a)).send({}).expect(403);
    const p = (await http().get('/plataforma/qualidade').set(bearer(sup)).expect(200)).body as { porCodigo: { codigo: string; total: number }[]; achados: { id: string }[]; rodadas: unknown[] };
    expect(p.achados.map((x) => x.id)).toContain(achP);
    expect(p.achados.map((x) => x.id)).not.toContain(achB); // empresa não entra no painel da plataforma
    expect(p.porCodigo.find((c) => c.codigo === 'teste_axb')?.total).toBeGreaterThanOrEqual(1);
    expect(p.rodadas.length).toBeGreaterThan(0);
    await http().post(`/plataforma/qualidade/achados/${achP}/resolver`).set(bearer(sup)).send({}).expect(204);
    await http().post(`/plataforma/qualidade/achados/${achP}/resolver`).set(bearer(sup)).send({}).expect(400);
  });

  it('o Início lista a pendência de qualidade só com achado alto aberto, da própria empresa', async () => {
    const itens = async (emp: string, t: string): Promise<{ id: string; link: string }[]> =>
      ((await http().get(`/empresas/${emp}/tarefas`).set(bearer(t)).expect(200)).body as { itens: { id: string; link: string }[] }).itens;
    const emp = await criarEmpresa('Qualidade D'); const outra = await criarEmpresa('Qualidade E');
    const [eD, eE] = [await criarUsuario('q-d'), await criarUsuario('q-e')];
    await vincular(eD, emp); await vincular(eE, outra);
    const [d, e] = [await entrar(eD), await entrar(eE)];
    expect((await itens(emp, d)).some((i) => i.id === 'qualidade')).toBe(false);
    await novo(emp, 'd-media', 'media');
    expect((await itens(emp, d)).some((i) => i.id === 'qualidade')).toBe(false);
    await novo(emp, 'd-alta');
    expect((await itens(emp, d)).find((i) => i.id === 'qualidade')?.link).toBe('/qualidade');
    expect((await itens(outra, e)).some((i) => i.id === 'qualidade')).toBe(false); // alto de outra empresa não aparece
    await http().get(`/empresas/${empA}/tarefas`).set(bearer(semRel)).expect(404); // sem relatorios/visualizar nem entra na lista
  });
});
