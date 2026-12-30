# Tailterm

Terminal SSH para Android. Em Máquinas, toque em Configurar para informar as
máquinas de consulta da sua tailnet e o usuário de login. O app usa Tailscale SSH
para ler a lista da primeira máquina de consulta que responder e mostra as
máquinas Linux e macOS com SSH, conectadas primeiro. Sem máquinas de consulta
configuradas, o app mostra o aviso e mantém as máquinas guardadas e manuais
disponíveis.

O usuário informado em Máquinas de consulta também vale para máquinas sem conta
própria. Nas opções de uma máquina, você pode informar outra conta para ela.
Listas antigas conservam os usuários que já usavam até você informar um usuário
compartilhado. Esvaziar a lista de consulta conserva a conta usada pelas outras
máquinas. Quando falta uma conta, o app pede o usuário antes de abrir a Sessão
ou os Arquivos.

Uma linha sob a barra indica de qual máquina de consulta veio a lista e há
quanto tempo. O botão Adicionar cadastra uma máquina pelo nome na tailnet ou
pelo endereço 100.x. Ela fica marcada como manual e pode ser removida. Se uma
máquina de consulta passar a listá-la, aparece uma entrada só, com os dados
dessa consulta.
A seção Recentes, acima da lista completa, mostra as 3 máquinas abertas numa
sessão mais recentemente, e o celular as lembra entre reinícios. Com mais de 8
máquinas, a barra oferece uma busca pelo nome que ignora maiúsculas e acentos.
Tocar e segurar o ícone do Tailterm oferece atalhos para até 4 máquinas
recentes: um atalho abre uma sessão nessa máquina ou retoma a que já está
aberta. Se o navegador de arquivos, uma tela de configuração, as opções de uma
máquina ou o formulário Adicionar estiver aberto, nada nele é descartado: o app
avisa ali mesmo e a sessão abre quando você fechar essa tela. Um atalho cuja
máquina saiu da lista não abre nada e avisa.
A chave do host é conferida antes do login, sem perguntar, com as chaves que o
Tailscale publica para a máquina; a chave de uma máquina de consulta é lembrada
no primeiro contato. Uma chave diferente recusa a conexão com um aviso. Só uma
máquina adicionada manualmente, sem chave publicada nem lembrada, pede para
confirmar a impressão digital, uma vez: a chave confirmada é lembrada, e remover
a máquina encerra as sessões abertas nela, esquece essa chave, as opções e os
rascunhos dela e a tira dos recentes e dos atalhos.

O menu de uma máquina na lista também abre a **Tela remota**: o app tenta o
servidor VNC daquela máquina na porta 5900, com uma porta alternativa válida só
para aquela visita (1 a 65535). A conexão só usa um endereço literal da tailnet
depois de confirmar que uma rota VPN cobre aquele endereço e que o socket saiu
pela interface dessa rota; uma VPN ligada sozinha não basta, e a rota não prova
qual app é a VPN. Se o servidor pedir senha VNC, ela é digitada em campo
mascarado, fica só em memória e é descartada ao conectar, ao cancelar, ao
girar a tela ou ao sair; nada de senha é gravado. A tela mostra a imagem
recebida, com toque para clicar, arrastar, rolar, pinçar para ampliar e arrastar
com dois dedos para mover, além do teclado na tela e de teclas especiais. Girar
o aparelho mantém a sessão; sair da tela ou mandar o app de verdade para segundo
plano encerra a conexão, sem serviço em primeiro plano. Falta de Tailscale, rota
não confirmada, rota perdida, servidor inacessível, senha recusada e queda da
conexão viram avisos com ação para tentar de novo ou voltar.

Um texto editado e ainda não salvo fica guardado na área privada do app, fora de
backup, até você salvar ou descartar. Se o Android encerrar o app, o texto volta
ao reabrir o mesmo arquivo na mesma máquina, com um aviso de rascunho recuperado.

Tudo o que o app guarda por máquina (chaves lembradas, opções, máquinas
adicionadas manualmente, máquinas recentes, atalhos e rascunhos) usa como identidade o nome da máquina: o primeiro
rótulo do nome MagicDNS ou, numa máquina adicionada manualmente, o nome ou
endereço digitado.

## Compilar, testar e instalar

Use o JDK 21 configurado no mise e instale a plataforma Android SDK 37.1 e o
Android SDK Platform-Tools. O `mise.toml` configura `ANDROID_HOME`. O build também
usa o programa `patch`, que já vem no macOS, para alterar o componente de terminal
([ADR 0004](docs/adr/0004-patch-termlib-sources.md)).

```sh
mise install
mise x -- ./gradlew assembleDebug
mise x -- ./gradlew test
mise x -- ./gradlew lintDebug
mise x -- sh -c '"$ANDROID_HOME/platform-tools/adb" install -r app/build/outputs/apk/debug/app-debug.apk'
```

Para instalar, conecte um dispositivo Android com depuração USB habilitada ou
inicie um emulador. O APK de depuração requer Android 12 (API 31) ou superior.

O lint do Android compara o app com `app/lint-baseline.xml` e falha em qualquer
erro novo, como uma chamada de API acima da 31. A linha de base só se regenera
(`mise x -- ./gradlew :app:updateLintBaseline`) para remover problemas já
corrigidos.

O GitHub Actions roda `./gradlew test assembleDebug` e `./gradlew lintDebug` a
cada pull request e push para `main`, incluindo a checagem de compatibilidade
com a API 31. Também falha se existir `app/src/test` ou `app/src/androidTest`
(os testes ficam em `:core`) e, num pull request, se algum commit tiver um
trailer `Co-Authored-By` ou uma linha "Generated with". Se a
execução falhar, os relatórios de teste e de lint disponíveis ficam acessíveis
por 7 dias. O APK não é publicado.

### Descoberta de Máquinas para iOS

A descoberta roda sem rede ou Xcode. Na raiz do repositório, use Swift 6.2 ou superior no Linux.

```sh
swift build --package-path ios/Packages/TailtermKit
swift test --package-path ios/Packages/TailtermKit
```

### iPhone e iPad

O app requer iOS ou iPadOS 26. Debug e Release usam a lista local e permitem adicionar Máquinas e editar preferências. A consulta à tailnet ainda está indisponível. Só em Debug, os argumentos de lançamento `-sample-machines` e `-sample-workspace` ativam exemplos sem rede.

No Mac com Xcode 26 ou superior selecionado e o runtime de simulador iOS 26+ instalado, rode `ios/Scripts/check.sh` na raiz. O comando baixa e confere o XcodeGen, gera o projeto temporário, compila para aparelho sem assinar e testa em simuladores de iPhone e iPad. A primeira linha indica onde ficam o log e as capturas. Veja [escopo e verificação](contracts/App/README.md).

Siga estes passos para instalar a versão Debug no seu aparelho com a conta gratuita.

1. Entre na sua Conta Apple em Xcode → Settings → Apple Accounts. Identifique o Team ID da Personal Team. Se necessário, selecione essa equipe em Signing & Capabilities de um projeto local e consulte `DEVELOPMENT_TEAM` nos ajustes de build.
2. Conecte o aparelho por USB, confirme a confiança e ative o [Modo de Desenvolvedor](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device). Reinicie e confirme. Copie o identificador (UDID) em Xcode → Window → Devices and Simulators.
3. Rode `ios/Scripts/install.sh SEU_TEAM_ID UDID SEU_BUNDLE_ID`, substituindo os três valores. Escolha um identificador exclusivo como `br.com.seunome.tailterm`. O Xcode registra o aparelho, assina e instala com a equipe indicada. Confirme a confiança no desenvolvedor nos Ajustes se solicitado.
4. O [perfil da Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account/) vence em sete dias. Repita o comando com os mesmos identificadores, sem apagar o app. Mantenha a assinatura só no Mac.
