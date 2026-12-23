import { Module } from '@nestjs/common';
import { AuthModule } from '../auth/auth.module.js';
import { AgendaController } from './agenda.controller.js';
import { CalendarioController } from './calendario.controller.js';
import { ImportacaoAgendaController } from './importacao.controller.js';

@Module({ imports: [AuthModule], controllers: [AgendaController, CalendarioController, ImportacaoAgendaController] })
export class AgendaModule {}
