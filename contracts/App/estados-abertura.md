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
