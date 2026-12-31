# Estados e saídas da Sessão

O que sai para a Máquina, o que é descartado, o que a tela mostra e o que o VoiceOver fala, em cada estado, para
cada coisa que pode acontecer. `SessionTableTests.testEveryCell` executa cada célula possível sobre a fila, o Shell e a
janela de produção, com uma Máquina em memória, e compara com o texto que está aqui. A tabela mora nesse teste:
`contracts/App/estados.py` escreve esta página, e `ios/Scripts/test-ci.sh` confere se as duas são iguais. Não edite aqui.

Como ler:

- **Sai na hora** é o que a Máquina recebe com o estado como está. **Sai depois** é o que ela recebe quando a espera do
  estado termina bem: o texto arrastado chega, a pessoa aceita a colagem, há espaço ou a conexão responde.
- Antes do evento, a pessoa já fez o que o estado pede. Em "Texto arrastado pendente", soltou `solto0` e digitou `a`.
  Em "Colagem pendente", colou `linhas` e digitou `a`. Em "Escrita presa" e em "Posse passando", `a` já está com a
  conexão, sem espaço, e `b` espera.
- Em "Compondo", `ni` ainda é texto provisório do teclado. A tecla, a colagem ou o texto solto seguinte o confirma antes.
  Em "Fora do app", só chega o que o sistema entrega sozinho, como o fim de um ditado.
- `x`, `/`, `Enter`, `colado`, `ditado` e `solto` são do evento. "tamanho" é o tamanho novo. "terminal" é a página sem faixa nem aviso.
- "conexão nova", em Reconectar, é o caso em que a lista responde. Se a Máquina saiu da lista ou há homônimas, a última saída
  continua, com o motivo e Ver máquinas (`testReconnectingToARemovedMachineOpensNothing`).
- Um traço quer dizer nada. A faixa de verificação e a de espera também aparecem sozinhas depois de 0,5 s.
- O painel do fim é falado pela página, não pela Sessão: título e motivo. Isso é da vista, e só o aparelho o prova.

O que só o Mac prova:

| O que | Teste |
| --- | --- |
| O gesto do sistema chega à fila certa: teclado, composição, colar, soltar | `SessionTests` |
| A faixa, o aviso e o painel desenhados, e as teclas extras desligadas | `SessionGalleryTests`, `ListGalleryTests` |
| Reconectar, Desconectar e fechar a aba pela tela | `SessionUITests` |
| O que o VoiceOver de fato diz, e a perda de foco do UIKit | Só no aparelho |

## Abrindo

Ainda não há terminal. Nada pode ser digitado, colado, solto ou redimensionado, e nada é descartado.

| O que acontece | A tela mostra | O VoiceOver fala | Teste |
| --- | --- | --- | --- |
| Tecla, colagem, texto arrastado, perda de foco, tamanho | Impossível: a página de conexão não tem terminal | | |
| Saída da Máquina | Impossível: a saída começa com a Sessão, e é guardada até ela aparecer | | |
| Ida e volta do fundo | A mesma página. Se a conexão caiu, o motivo. Se a Sessão abriu com o app fora, a verificação vem antes da primeira tecla | O motivo, ou a verificação | `ConnectionWindowTests`, `testASessionThatOpensWhileOutIsCheckedToo` |
| Abrir em outra janela | As duas esperam, e uma Sessão só abre | — | `testOneAnswerOpensOneSessionThatOneWindowHas` |
| Terminal recusado (`channelRefused`) | "O terminal de {máquina} não abriu" / "A máquina recusou abrir o terminal.", com Tentar de novo e Voltar | O título e o motivo (só no aparelho) | `testEndingsSayWhatHappenedAndWhatToDo` |
| Terminal fechado antes de responder (`channelEnded`) | O mesmo título / "A máquina fechou o terminal antes de responder. O comando pode ter sido executado.", com Tentar de novo e Voltar. O app não repete sozinho | O título e o motivo (só no aparelho) | `testEndingsSayWhatHappenedAndWhatToDo` |
| Queda | "Não foi possível conectar a {máquina}" e o motivo | O título e o motivo (só no aparelho) | `testEndingsSayWhatHappenedAndWhatToDo` |
| Cancelar ou Voltar | Máquinas. A tentativa acaba | — | `testLeavingAWaitingWindowLeavesTheSessionToTheOther` |
| Reconectar, Desconectar, fechar a aba | Impossível: não há Sessão | | |

O terminal que já estava aberto e que a Máquina encerrou não é este caso: ele fica em "Encerrada", com a última saída.

## À espera da primeira saída

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | x Enter | — | — | terminal | — |
| Colagem e Enter | colado Enter | — | — | terminal | — |
| Tecla extra de texto e Enter | / Enter | — | — | terminal | — |
| Ditado e Enter | ditado Enter | — | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | solto Enter | — | — | terminal | — |
| Texto arrastado que falha | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | — | — | terminal | — |
| Ajuste de tamanho | tamanho | — | — | terminal | — |
| Saída da Máquina | — | — | — | terminal | “Senha:” |
| Ida e volta do fundo | — | — | — | terminal | — |
| Abrir em outra janela | — | — | — | terminal | — |
| Queda | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| O shell sai com zero | — | — | — | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas | — |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | — | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Digitando

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | x Enter | — | — | terminal | — |
| Colagem e Enter | colado Enter | — | — | terminal | — |
| Tecla extra de texto e Enter | / Enter | — | — | terminal | — |
| Ditado e Enter | ditado Enter | — | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | solto Enter | — | — | terminal | — |
| Texto arrastado que falha | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | — | — | terminal | — |
| Ajuste de tamanho | tamanho | — | — | terminal | — |
| Saída da Máquina | — | — | — | terminal | “Senha:” |
| Ida e volta do fundo | — | — | — | terminal | — |
| Abrir em outra janela | — | — | — | terminal | — |
| Queda | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| O shell sai com zero | — | — | — | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas | — |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | — | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Compondo

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | ni x Enter | — | — | terminal | — |
| Colagem e Enter | ni colado Enter | — | — | terminal | — |
| Tecla extra de texto e Enter | ni / Enter | — | — | terminal | — |
| Ditado e Enter | ni ditado Enter | — | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | ni solto Enter | — | — | terminal | — |
| Texto arrastado que falha | ni | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | ni | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Ajuste de tamanho | tamanho | ni | — | terminal | — |
| Saída da Máquina | — | ni | — | terminal | “Senha:” |
| Ida e volta do fundo | — | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Abrir em outra janela | — | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Queda | — | — | ni | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | ni | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | ni | Máquinas, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | ni | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Texto arrastado pendente

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | solto0 a x Enter | — | terminal | — |
| Colagem e Enter | — | solto0 a colado Enter | — | terminal | — |
| Tecla extra de texto e Enter | — | solto0 a / Enter | — | terminal | — |
| Ditado e Enter | — | solto0 a ditado Enter | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | — | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| O texto esperado falha, e a linha continua depois do aviso | x Enter | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que chega | — | solto0 a solto Enter | — | terminal | — |
| Texto arrastado que falha | — | solto0 a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | solto0 a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Ajuste de tamanho | tamanho | solto0 a | — | terminal | — |
| Saída da Máquina | — | solto0 a | — | terminal | “Senha:” |
| Ida e volta do fundo | — | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Abrir em outra janela | — | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Queda | — | — | solto0 a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | solto0 a | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | solto0 a | Máquinas, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | solto0 a | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Colagem pendente

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | linhas a x Enter | — | Confirmar colagem | — |
| Colagem e Enter | — | linhas a colado Enter | — | Confirmar colagem | — |
| Tecla extra de texto e Enter | — | linhas a / Enter | — | Confirmar colagem | — |
| Ditado e Enter | — | linhas a ditado Enter | — | Confirmar colagem | — |
| Recusar a colagem | — | — | linhas a | terminal, depois “Colagem cancelada. O que você digitou depois também foi descartado.” | “Colagem cancelada. O que você digitou depois também foi descartado.” |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | linhas a solto Enter | — | Confirmar colagem | — |
| Texto arrastado que falha | — | linhas a | solto Enter | Confirmar colagem, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | linhas a | solto Enter | Confirmar colagem, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | Impossível: só a pergunta toma o foco, e o app não conta isso como perda | | | | |
| Ajuste de tamanho | tamanho | linhas a | — | Confirmar colagem | — |
| Saída da Máquina | — | linhas a | — | Confirmar colagem | “Senha:” |
| Ida e volta do fundo | — | — | linhas a | terminal, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.” |
| Abrir em outra janela | — | — | linhas a | terminal, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.” |
| Queda | — | — | linhas a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | linhas a | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | linhas a | Máquinas, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | linhas a | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Escrita presa, sem espaço

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | a b x Enter | — | terminal | — |
| Colagem e Enter | — | a b colado Enter | — | terminal | — |
| Tecla extra de texto e Enter | — | a b / Enter | — | terminal | — |
| Ditado e Enter | — | a b ditado Enter | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | a b solto Enter | — | terminal | — |
| Texto arrastado que falha | — | a b | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | a b | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | a b | — | terminal | — |
| Ajuste de tamanho | — | a b tamanho | — | terminal | — |
| Saída da Máquina | — | a b | — | terminal | “Senha:” |
| Ida e volta do fundo | — | a | b | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Abrir em outra janela | — | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Queda | — | — | a b | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | a b | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | a | b | Máquinas, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | a b | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Escrita presa, sem nada atrás

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | a x Enter | — | terminal | — |
| Colagem e Enter | — | a colado Enter | — | terminal | — |
| Tecla extra de texto e Enter | — | a / Enter | — | terminal | — |
| Ditado e Enter | — | a ditado Enter | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | a solto Enter | — | terminal | — |
| Texto arrastado que falha | — | a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | a | — | terminal | — |
| Ajuste de tamanho | — | a tamanho | — | terminal | — |
| Saída da Máquina | — | a | — | terminal | “Senha:” |
| Ida e volta do fundo | — | a | — | terminal | — |
| Abrir em outra janela | — | a | — | aviso da espera, com Desconectar | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.” |
| Queda | — | — | a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | a | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | a | — | Máquinas | — |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | a | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Fora do app

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | Impossível: ninguém toca num app que está fora | | | | |
| Colagem e Enter | Impossível: ninguém toca num app que está fora | | | | |
| Tecla extra de texto e Enter | Impossível: ninguém toca num app que está fora | | | | |
| Ditado e Enter | — | — | ditado Enter | nada, o app está fora, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | Impossível: ninguém toca num app que está fora | | | | |
| Texto arrastado que falha | Impossível: ninguém toca num app que está fora | | | | |
| Texto arrastado que vence o prazo | Impossível: ninguém toca num app que está fora | | | | |
| Perda de foco | Impossível: ninguém toca num app que está fora | | | | |
| Ajuste de tamanho | tamanho | — | — | nada, o app está fora | — |
| Saída da Máquina | — | — | — | nada, o app está fora | — |
| Ida e volta do fundo | Impossível: ninguém toca num app que está fora | | | | |
| Abrir em outra janela | Impossível: ninguém toca num app que está fora | | | | |
| Queda | — | — | — | nada, o app está fora, depois saída e painel “A conexão com {máquina} caiu” | — |
| O shell sai com zero | — | — | — | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | — | nada, o app está fora | — |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | Impossível: ninguém toca num app que está fora | | | | |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Verificação na volta do fundo

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | — | x Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Colagem e Enter | — | — | colado Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Tecla extra de texto e Enter | — | — | / Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Ditado e Enter | — | — | ditado Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Texto arrastado que falha | — | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Texto arrastado que vence o prazo | — | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Perda de foco | — | — | — | “Verificando a conexão…” | “Verificando a conexão…” |
| Ajuste de tamanho | tamanho | — | — | “Verificando a conexão…” | “Verificando a conexão…” |
| Saída da Máquina | — | — | — | “Verificando a conexão…” | “Verificando a conexão…”, “Senha:” |
| Ida e volta do fundo | — | — | — | “Verificando a conexão…” | “Verificando a conexão…”, “Verificando a conexão…” |
| Abrir em outra janela | — | — | — | “Verificando a conexão…” | “Verificando a conexão…” |
| Queda | — | — | — | saída e painel “A conexão com {máquina} caiu” | “Verificando a conexão…” |
| O shell sai com zero | — | — | — | Desconectado | “Verificando a conexão…” |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas | “Verificando a conexão…” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | — | Desconectado | “Verificando a conexão…” |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Posse passando para outra janela

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | a | b x Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Colagem e Enter | — | a | b colado Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Tecla extra de texto e Enter | — | a | b / Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Ditado e Enter | — | a | b ditado Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Texto arrastado que falha | — | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Texto arrastado que vence o prazo | — | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Perda de foco | — | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Ajuste de tamanho | — | a tamanho | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Saída da Máquina | — | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”, “Senha:” |
| Ida e volta do fundo | — | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Abrir em outra janela | — | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Queda | — | — | a b | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | — |
| O shell sai com zero | — | — | a b | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | a | b | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.” |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | a b | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |

## Queda

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | — | x Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Colagem e Enter | — | — | colado Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Tecla extra de texto e Enter | — | — | / Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Ditado e Enter | — | — | ditado Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Texto arrastado que falha | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Texto arrastado que vence o prazo | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Perda de foco | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Ajuste de tamanho | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Saída da Máquina | Impossível: a conexão já acabou | | | | |
| Ida e volta do fundo | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Abrir em outra janela | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Queda | Impossível: a conexão já acabou | | | | |
| O shell sai com zero | Impossível: a conexão já acabou | | | | |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas, depois saída e painel “A conexão com {máquina} caiu” | — |
| Reconectar | — | — | — | conexão nova, sem a saída anterior | — |
| Desconectar | Impossível: a conexão já acabou | | | | |
| Fechar a aba | — | — | — | Máquinas | — |

## Reconexão, antes da resposta da lista

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | — | x Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Colagem e Enter | — | — | colado Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Tecla extra de texto e Enter | — | — | / Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Ditado e Enter | — | — | ditado Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Texto arrastado que falha | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Texto arrastado que vence o prazo | — | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | — |
| Perda de foco | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Ajuste de tamanho | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Saída da Máquina | Impossível: a conexão já acabou | | | | |
| Ida e volta do fundo | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Abrir em outra janela | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| Queda | Impossível: a conexão já acabou | | | | |
| O shell sai com zero | Impossível: a conexão já acabou | | | | |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas, depois saída e painel “A conexão com {máquina} caiu” | — |
| Reconectar | — | — | — | saída e painel “A conexão com {máquina} caiu”, depois conexão nova, sem a saída anterior | — |
| Desconectar | Impossível: a conexão já acabou | | | | |
| Fechar a aba | — | — | — | Máquinas | — |

## Encerrada

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | — | — | x Enter | saída e painel “Sessão encerrada” | — |
| Colagem e Enter | — | — | colado Enter | saída e painel “Sessão encerrada” | — |
| Tecla extra de texto e Enter | — | — | / Enter | saída e painel “Sessão encerrada” | — |
| Ditado e Enter | — | — | ditado Enter | saída e painel “Sessão encerrada” | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | — | — | solto Enter | saída e painel “Sessão encerrada” | — |
| Texto arrastado que falha | — | — | solto Enter | saída e painel “Sessão encerrada” | — |
| Texto arrastado que vence o prazo | — | — | solto Enter | saída e painel “Sessão encerrada” | — |
| Perda de foco | — | — | — | saída e painel “Sessão encerrada” | — |
| Ajuste de tamanho | — | — | — | saída e painel “Sessão encerrada” | — |
| Saída da Máquina | Impossível: a conexão já acabou | | | | |
| Ida e volta do fundo | — | — | — | saída e painel “Sessão encerrada” | — |
| Abrir em outra janela | — | — | — | saída e painel “Sessão encerrada” | — |
| Queda | Impossível: a conexão já acabou | | | | |
| O shell sai com zero | Impossível: a conexão já acabou | | | | |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas, depois saída e painel “Sessão encerrada” | — |
| Reconectar | — | — | — | conexão nova, sem a saída anterior | — |
| Desconectar | Impossível: a conexão já acabou | | | | |
| Fechar a aba | — | — | — | Máquinas | — |

## Fora da lista

| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |
| --- | --- | --- | --- | --- | --- |
| Tecla e Enter | x Enter | — | — | terminal | — |
| Colagem e Enter | colado Enter | — | — | terminal | — |
| Tecla extra de texto e Enter | / Enter | — | — | terminal | — |
| Ditado e Enter | ditado Enter | — | — | terminal | — |
| Recusar a colagem | Impossível: não há pergunta | | | | |
| O texto esperado falha | Impossível: nenhum texto é esperado | | | | |
| O texto esperado falha, e a linha continua depois do aviso | Impossível: nenhum texto é esperado | | | | |
| Texto arrastado que chega | solto Enter | — | — | terminal | — |
| Texto arrastado que falha | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Texto arrastado que vence o prazo | — | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” |
| Perda de foco | — | — | — | terminal | — |
| Ajuste de tamanho | tamanho | — | — | terminal | — |
| Saída da Máquina | — | — | — | terminal | “Senha:” |
| Ida e volta do fundo | — | — | — | terminal | — |
| Abrir em outra janela | — | — | — | terminal | — |
| Queda | — | — | — | saída e painel “A conexão com {máquina} caiu” | — |
| O shell sai com zero | — | — | — | Desconectado | — |
| A janela fecha, e outra volta à Sessão | — | — | — | Máquinas | — |
| Reconectar | Impossível: só aparece no painel do fim | | | | |
| Desconectar | — | — | — | Desconectado | — |
| Fechar a aba | Impossível: só aparece no painel do fim | | | | |
