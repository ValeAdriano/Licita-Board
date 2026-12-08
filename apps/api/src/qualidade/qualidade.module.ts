import { Module } from '@nestjs/common';
import { AuthModule } from '../auth/auth.module.js';
import { QualidadeController } from './qualidade.controller.js';

@Module({ imports: [AuthModule], controllers: [QualidadeController] })
export class QualidadeModule {}
