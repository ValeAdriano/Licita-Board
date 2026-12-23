import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, cnpjFicticio, contarJobs, criarEmpresa, criarUsuario, ipNovo, SENHA, servidor, subirApp, totpDaUri, vincular } from './apoio.js';

interface Painel {
  aberta: boolean; agora: string; marcos: { id: string; marco: string; corrigido: boolean; quem: string }[]; prazos: { id: string; fim: string | null; duracaoMin: number | null }[]
  evento: { status: string } | null; itens: { participacaoId: string }[]; motivos: { recomendacao: string; achados: { descricao: string }[] }[] | null; pisos: { piso: string }[] | null
}

// Modo sessão (spec 09 §6): marcos, prazo de intenção, motivos e piso só para quem pode, "não vamos recorrer", A x B de cada rota.
describe('modo sessão: marcos, sigilo e A x B', () => {
  let app: INestApplication;
  const http = () => request.agent(servidor(app)).set('X-Forwarded-For', ipNovo());
  const bearer = (t: string) => ({ Authorization: `Bearer ${t}` });
  async function entrar(email: string): Promise<string> {
    const t0 = ((await http().post('/auth/login').send({ email, senha: SENHA, plataforma: 'ios' }).expect(200)).body as { token: string }).token;
    const uri = ((await http().post('/auth/mfa/cadastrar').set(bearer(t0)).send({ senha: SENHA }).expect(200)).body as { uri: string }).uri;
    return ((await http().post('/auth/mfa/confirmar').set(bearer(t0)).send({ codigo: totpDaUri(uri) }).expect(200)).body as { token: string }).token;
  }
  let empA: string; let empB: string; let a: string; let b: string; let operador: string; let leitor: string; let ac: string; let part: string; let cliente: string;
  const marcar = (t: string, corpo: object, e = empA) => http().post(`/empresas/${e}/acompanhamentos/${ac}/sessao/marcos`).set(bearer(t)).send(corpo);
  const ler = async (t: string) => (await http().get(`/empresas/${empA}/acompanhamentos/${ac}/sessao`).set(bearer(t)).expect(200)).body as Painel;

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Sessão A'); empB = await criarEmpresa('Sessão B');
    const [eA, eB, eO, eL] = await Promise.all([criarUsuario('se-a'), criarUsuario('se-b'), criarUsuario('se-o'), criarUsuario('se-l')]);
    const eC = await criarUsuario('se-c'); // à parte: a API recusa mais de 4 senhas calculadas ao mesmo tempo
    await vincular(eA, empA); await vincular(eB, empB);
    await vincular(eO, empA, 'OPERADOR', ['agenda:visualizar', 'agenda:editar', 'editais:visualizar']);
    await vincular(eL, empA, 'OPERADOR', ['agenda:visualizar', 'editais:visualizar']);
    await vincular(eC, empA, 'CLIENTE', ['agenda:visualizar', 'juridico:visualizar']);
    [a, b, operador, leitor] = await Promise.all([entrar(eA), entrar(eB), entrar(eO), entrar(eL)]);
    cliente = await entrar(eC);
    const um = async (q: string, p: unknown[]) => (await admin.query<{ id: string }>(q, p)).rows[0]?.id ?? '';
    const orgao = await um(`insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values ($1, 'Órgão Sessão', 'PR', '4106902') returning id`, [cnpjFicticio()]);
    const edital = await um(`insert into pub.editais (fonte_id, id_externo, orgao_id, objeto, hash_conteudo) values ((select id from ops.fontes where slug = 'pncp'), $1, $2, 'Objeto', repeat('d', 64)) returning id`, [`SE-${crypto.randomUUID()}`, orgao]);
    const item = await um(`insert into pub.edital_itens (edital_id, numero_item, descricao) values ($1, 1, 'Veículo') returning id`, [edital]);
    ac = await um(`insert into priv.acompanhamentos (empresa_id, edital_id) values ($1, $2) returning id`, [empA, edital]);
    part = await um(`insert into priv.participacoes (empresa_id, acompanhamento_id, item_id) values ($1, $2, $3) returning id`, [empA, ac, item]);
    const parecer = await um(`insert into priv.pareceres_recursais (empresa_id, participacao_id, concorrente, recomendacao, recomendada_em) values ($1, $2, 'Concorrente X', 'recorrer', now()) returning id`, [empA, part]);
    await admin.query(`insert into priv.parecer_achados (empresa_id, parecer_id, origem, tipo, descricao, prova, classificacao) values ($1, $2, 'manual', 'certidao', 'Certidão vencida', 'página 3', 'forte'), ($1, $2, 'manual', 'outro', 'Sem prova nenhuma', null, 'forte')`, [empA, parecer]);
  });
  afterAll(async () => { await app.close(); });

  it('abre, marca o prazo, corrige e avisa; a contagem usa o relógio do servidor', async () => {
    expect((await ler(operador)).aberta).toBe(false);
    await marcar(operador, { marco: 'prazo_intencao_aberto', duracaoMin: 10 }).expect(400); // sessão fechada
    await marcar(leitor, { marco: 'sessao_aberta' }).expect(404);
    await marcar(operador, { marco: 'sessao_aberta', extra: 1 }).expect(400);
    await marcar(operador, { marco: 'sessao_aberta' }).expect(201);
    await marcar(operador, { marco: 'prazo_intencao_aberto', duracaoMin: 0 }).expect(400);
    const antes = await contarJobs('alerta_sessao', [empA]);
    const m = (await marcar(operador, { marco: 'prazo_intencao_aberto', duracaoMin: 10 }).expect(201)).body as { id: string };
    expect(await contarJobs('alerta_sessao', [empA])).toBe(antes + 1);
    await http().post(`/empresas/${empA}/sessao/marcos/${m.id}/corrigir`).set(bearer(operador)).send({ duracaoMin: 30 }).expect(201);
    const p = await ler(operador);
    expect([p.aberta, p.prazos.map((x) => x.duracaoMin), p.evento?.status]).toEqual([true, [30], 'sugerido']);
    const falta = (new Date(p.prazos[0]?.fim ?? 0).getTime() - new Date(p.agora).getTime()) / 60_000;
    expect(falta).toBeGreaterThan(28.5); expect(falta).toBeLessThanOrEqual(30);
    expect(p.marcos.filter((x) => x.marco === 'prazo_intencao_aberto').map((x) => x.corrigido).sort()).toEqual([false, true]);
  });

  it('motivos só com juridico/visualizar e só os que têm prova; piso só para quem pode ver', async () => {
    const op = await ler(operador);
    expect([op.motivos, op.pisos]).toEqual([null, null]);
    const adm = await ler(a);
    expect(adm.motivos?.[0]?.recomendacao).toBe('recorrer');
    expect(adm.motivos?.[0]?.achados.map((x) => x.descricao)).toEqual(['Certidão vencida']);
    expect(adm.pisos).toEqual([]); // nenhum mínimo aprovado
    expect(adm.itens).toHaveLength(1);
    await http().get(`/empresas/${empA}/acompanhamentos/${ac}/sessao`).set(bearer(cliente)).expect(404); // cliente não acompanha a sessão
  });

  it('"não vamos recorrer" é do jurídico e pede justificativa; manifestar conclui a intenção', async () => {
    const nao = (t: string, corpo: object, e = empA) => http().post(`/empresas/${e}/acompanhamentos/${ac}/sessao/nao-recorrer`).set(bearer(t)).send(corpo);
    await nao(operador, { justificativa: 'sem chance de reverter' }).expect(404);
    await nao(a, { justificativa: 'curta' }).expect(400);
    await marcar(operador, { marco: 'prazo_intencao_aberto', duracaoMin: 5, participacaoId: part }).expect(201);
    const [curto, longo] = (await ler(a)).prazos;
    expect([curto?.duracaoMin, longo?.duracaoMin]).toEqual([5, 30]);
    await nao(a, { justificativa: 'sem chance de reverter' }).expect(400); // dois prazos: precisa dizer qual
    await nao(a, { justificativa: 'sem chance de reverter', prazoId: curto?.id }).expect(204);
    const resta = await ler(a);
    expect([resta.evento?.status, resta.prazos.map((x) => x.id)]).toEqual(['sugerido', [longo?.id]]);
    await marcar(operador, { marco: 'intencao_manifestada', prazoId: longo?.id }).expect(201);
    const fim = await ler(a);
    expect([fim.evento?.status, fim.prazos]).toEqual(['protocolado', []]);
    await nao(a, { justificativa: 'mudamos de ideia depois' }).expect(400);
  });

  it('B não vê nem registra nada da sessão de A (404)', async () => {
    const marco = (await ler(a)).marcos[0]?.id ?? '';
    for (const e of [empA, empB]) {
      await http().get(`/empresas/${e}/acompanhamentos/${ac}/sessao`).set(bearer(b)).expect(404);
      await marcar(b, { marco: 'sessao_encerrada' }, e).expect(404);
      await http().post(`/empresas/${e}/sessao/marcos/${marco}/corrigir`).set(bearer(b)).send({}).expect(404);
      await http().post(`/empresas/${e}/acompanhamentos/${ac}/sessao/nao-recorrer`).set(bearer(b)).send({ justificativa: 'tentando de fora da empresa' }).expect(404);
    }
  });
});
