import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, cnpjFicticio, contarJobs, criarEmpresa, criarUsuario, ipNovo, lembrarMfa, SENHA, servidor, stepUp, subirApp, totpDaUri, vincular } from './apoio.js';

// Declarações da Fase 08 §8: preenchimento, aprovação com reautenticação, download da final e A x B de cada endpoint.
describe('declarações: fluxo e A x B', () => {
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
  const um = async (sql: string, p: unknown[]) => (await admin.query<{ id: string }>(sql, p)).rows[0]?.id ?? '';
  type Lida = { id: string; titulo: string; status: string; textoPronto: string; pendencias: string[]; versao: string; temPdf: boolean };

  let empA: string; let empB: string; let a: string; let b: string; let editor: string; let leitor: string; let acomp: string; let rep: string; let decl: string;
  const lista = async (token: string, empresa = empA) => (await http().get(`/empresas/${empresa}/acompanhamentos/${acomp}/declaracoes`).set(bearer(token)).expect(200)).body as Lida[];

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Declara A'); empB = await criarEmpresa('Declara B');
    const [eA, eB, eE, eL] = await Promise.all([criarUsuario('dc-a'), criarUsuario('dc-b'), criarUsuario('dc-e'), criarUsuario('dc-l')]);
    await vincular(eA, empA); await vincular(eB, empB);
    await vincular(eE, empA, 'OPERADOR', ['propostas:visualizar', 'propostas:cadastrar', 'propostas:editar']);
    await vincular(eL, empA, 'OPERADOR', ['propostas:visualizar']);
    [a, b, editor, leitor] = await Promise.all([entrar(eA), entrar(eB), entrar(eE), entrar(eL)]);
    const orgao = await um(`insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values ($1, 'Órgão Declara', 'PR', '4106902') returning id`, [cnpjFicticio()]);
    const edital = await um(`insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo) values ((select id from ops.fontes where slug = 'pncp'), $1, $2, '9/2026', 'Objeto', repeat('d', 64)) returning id`, [`DC-${crypto.randomUUID()}`, orgao]);
    acomp = await um(`insert into priv.acompanhamentos (empresa_id, edital_id) values ($1, $2) returning id`, [empA, edital]);
    rep = await um(`insert into core.representantes (empresa_id, tipo, nome, cpf_cifrado, cpf_mascara, cpf_hash, cargo) values ($1, 'SOCIO_ADMINISTRADOR', 'Ana Fictícia', '{"v":1,"dek":"AwMDAwMDAwMDAwMDWs7ANpmNfrFp5lKrYrYW7a/+lBPp+qmFUh025GzZztjAjAvOQqnWWi0Gbe39S6cx","iv":"AgICAgICAgICAgIC","ct":"ZL6oPy96sZSrjNmwOcqy3s2bpYqYxRwVPyjJbhwB7BFbac+93VU="}', '***', repeat('e', 64), 'Sócia') returning id`, [empA]);
    await admin.query(`insert into core.representante_poderes (representante_id, empresa_id, poder) values ($1, $2, 'assinar_declaracoes')`, [rep, empA]);
  });
  afterAll(async () => { await app.close(); });

  it('rascunho mostra o que falta; preenchido, aprova com reautenticação e pede o documento', async () => {
    const texto = 'A empresa {{empresa}} declara ao {{orgao}} que cumpre o edital {{edital}}.';
    await http().post(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes`).set(bearer(leitor)).send({ titulo: 'Anexo IV', texto }).expect(404);
    await http().post(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes`).set(bearer(editor)).send({ titulo: 'Anexo IV', texto: 'curto' }).expect(400);
    decl = ((await http().post(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes`).set(bearer(editor)).send({ titulo: 'Anexo IV', texto }).expect(201)).body as { id: string }).id;
    expect((await lista(leitor))[0]?.pendencias).toEqual(expect.arrayContaining(['escolha quem assina', 'falta preencher: local']));
    await http().post(`/empresas/${empA}/declaracoes/${decl}/aprovar`).set(bearer(a)).send({ versao: 'x'.repeat(32) }).expect(400);
    await http().put(`/empresas/${empA}/declaracoes/${decl}`).set(bearer(editor)).send({ titulo: 'Anexo IV', texto, representanteId: rep, local: 'Curitiba' }).expect(200);
    const [d] = await lista(leitor);
    expect(d).toMatchObject({ status: 'rascunho', pendencias: [], temPdf: false });
    expect(d?.textoPronto).toMatch(/^A empresa .*Declara A.* declara ao Órgão Declara que cumpre o edital 9\/2026\.\n\nCuritiba, \d+ de \S+ de \d{4}\.\n\n\n_+\nAna Fictícia · Sócia\n.* · CNPJ \S+$/);
    await http().post(`/empresas/${empA}/declaracoes/${decl}/aprovar`).set(bearer(editor)).send({ versao: d?.versao }).expect(404); // sem propostas/aprovar
    await http().post(`/empresas/${empA}/declaracoes/${decl}/aprovar`).set(bearer(a)).send({ versao: 'x'.repeat(32) }).expect(400); // leu outro texto
    await http().post(`/empresas/${empA}/declaracoes/${decl}/aprovar`).set(bearer(a)).send({ versao: d?.versao }).expect(403); // sem o código do autenticador
    const antes = await contarJobs('gerar_declaracao', [empA, empB]);
    const su = await stepUp(app, a, 'proposta_final'); a = su.token;
    await http().post(`/empresas/${empA}/declaracoes/${decl}/aprovar`).set(bearer(a)).send({ versao: d?.versao, stepUp: su.id }).expect(202);
    expect(await contarJobs('gerar_declaracao', [empA, empB])).toBe(antes + 1);
    await http().put(`/empresas/${empA}/declaracoes/${decl}`).set(bearer(editor)).send({ titulo: 'Outro', texto }).expect(400);
    await http().delete(`/empresas/${empA}/declaracoes/${decl}`).set(bearer(editor)).expect(400);
    await http().post(`/empresas/${empA}/declaracoes/${decl}/download`).set(bearer(leitor)).send({}).expect(404); // ainda sem documento
  });

  it('trechos do edital que falam em declaração: literais, com arquivo e página; sem texto lido, avisa', async () => {
    const ler = async () => (await http().get(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes/trechos`).set(bearer(leitor)).expect(200)).body as unknown;
    expect(await ler()).toEqual({ lido: false, trechos: [] });
    const edital = await um('select edital_id as id from priv.acompanhamentos where id = $1', [acomp]);
    const arquivo = await um(`insert into pub.edital_arquivos (edital_id, titulo, url_origem, status_arquivo) values ($1, 'Anexos.pdf', 'https://exemplo.gov.br/a.pdf', 'liberado') returning id`, [edital]);
    await admin.query(`insert into pub.trechos (edital_id, arquivo_id, pagina, texto) values ($1, $2, 32, E'ANEXO IV\nDECLARAÇÃO DE MENOR')`, [edital, arquivo]);
    expect(await ler()).toEqual({ lido: true, trechos: [{ arquivo: 'Anexos.pdf', pagina: 32, texto: 'DECLARAÇÃO DE MENOR' }] });
  });

  it('final: baixa, serve de base para outra e não muda', async () => {
    await admin.query(`update priv.declaracoes set status = 'final', arquivo_chave = 'declaracoes/t.docx', arquivo_sha256 = repeat('b', 64), gerado_em = now() where id = $1`, [decl]); // worker simulado
    expect([200, 503]).toContain((await http().post(`/empresas/${empA}/declaracoes/${decl}/download`).set(bearer(leitor)).send({})).status); // 503 sem armazenamento de teste
    await http().post(`/empresas/${empA}/declaracoes/${decl}/download`).set(bearer(leitor)).send({ formato: 'pdf' }).expect(404);
    expect((await admin.query(`select formato from priv.arquivo_downloads where registro_id = $1`, [decl])).rows).toEqual([{ formato: 'docx' }]); // só o que saiu
    await http().post(`/empresas/${empA}/declaracoes/${decl}/devolver`).set(bearer(editor)).expect(400);
    const copia = ((await http().post(`/empresas/${empA}/declaracoes/${decl}/duplicar`).set(bearer(editor)).expect(201)).body as { id: string }).id;
    expect((await lista(leitor)).map((d) => d.status)).toEqual(['final', 'rascunho']);
    await http().delete(`/empresas/${empA}/declaracoes/${copia}`).set(bearer(leitor)).expect(404);
    await http().delete(`/empresas/${empA}/declaracoes/${copia}`).set(bearer(editor)).expect(204);
    expect(await lista(leitor)).toHaveLength(1);
  });

  it('A x B: B não lê, não cria, não altera e não baixa nada de A, por nenhuma das empresas', async () => {
    const texto = 'Texto de invasor com campos {{cnpj}}';
    const su = await stepUp(app, b, 'proposta_final'); b = su.token;
    const rascunho = ((await http().post(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes`).set(bearer(editor)).send({ titulo: 'Alvo', texto: 'Texto do alvo' }).expect(201)).body as { id: string }).id;
    const antes = (await admin.query('select * from priv.declaracoes order by id')).rows;
    const jobs = await contarJobs('gerar_declaracao', [empA, empB]);
    await http().get(`/empresas/${empA}/acompanhamentos/${acomp}/declaracoes`).set(bearer(b)).expect(404);
    for (const e of [empA, empB]) await http().get(`/empresas/${e}/acompanhamentos/${acomp}/declaracoes/trechos`).set(bearer(b)).expect(404);
    expect(await lista(b, empB)).toEqual([]);
    for (const e of [empA, empB]) {
      await http().post(`/empresas/${e}/acompanhamentos/${acomp}/declaracoes`).set(bearer(b)).send({ titulo: 'Invasor', texto }).expect(404);
      for (const id of [decl, rascunho]) {
        await http().put(`/empresas/${e}/declaracoes/${id}`).set(bearer(b)).send({ titulo: 'Invasor', texto }).expect(404);
        await http().delete(`/empresas/${e}/declaracoes/${id}`).set(bearer(b)).expect(404);
        for (const [acao, corpo] of [['aprovar', { versao: 'x'.repeat(32), stepUp: su.id }], ['devolver', {}], ['duplicar', {}], ['download', { formato: 'docx' }]] as const) {
          const r = await http().post(`/empresas/${e}/declaracoes/${id}/${acao}`).set(bearer(b)).send(corpo).expect(404);
          expect(r.body).not.toHaveProperty('url');
        }
      }
    }
    // representante de A numa declaração de B
    await http().post(`/empresas/${empB}/acompanhamentos/${acomp}/declaracoes`).set(bearer(b)).send({ titulo: 'Invasor', texto, representanteId: rep }).expect(400);
    expect((await admin.query('select * from priv.declaracoes order by id')).rows).toEqual(antes);
    expect(await contarJobs('gerar_declaracao', [empA, empB])).toBe(jobs);
  });
});
