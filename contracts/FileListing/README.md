# File browser · listagem em memória

O [pacote](../../ios/Packages/FileListing) recebe entradas de uma pasta, visibilidade de ocultos e fuso. Cada linha conserva a entrada recebida. O adaptador de Remote files fornece o primeiro salto do link e o resultado da resolução. A tela traduz os casos de ação, unidade e detalhes. A listagem não navega, resolve links nem lê conteúdo.

## Mapa de verificação

Os [testes Swift](../../ios/Packages/FileListing/Tests/FileListingTests/ListingTests.swift) usam a API pública. Os IDs abaixo permanecem em avaliação. A1 exige ainda capturas claras e escuras no iPhone em todas as telas.

| ID | Referência Android e critério de design | Evidência Linux | Só com Mac ou aparelho |
| --- | --- | --- | --- |
| P-096 | `SftpRemoteFiles.list`, `FileBrowserTest.togglingHiddenFilesShowsAndHidesThemInTheCurrentFolder`, `FilesScreen` · S1, F2 | `hiddenToggle` exclui os componentes especiais, começa com ocultos fora, preserva a ordem e distingue lista sem linhas de pasta comprovadamente vazia. | Mac para tela vazia, botão e anúncio de estado. Aparelho para VoiceOver. O histórico de `FileBrowserHistoryTest` pertence à navegação. |
| P-097 | `ListingOrder.kt`, `RemoteFilesListingTest` · A6 | `folderInMemory`, `portuguesePrimaryOrder`, `primaryTiesUseExactUTF16`, `decimalRuns`, `tenThousandEntries`. Rotações e inversões cobrem os conjuntos Kotlin, inclusive 1𝟎, 1e e 9. | Mac para repetir os vetores no SDK Apple e conferir a lista em 320, 375 e 500 pt. |
| P-098 | `MiddleEllipsis.kt`, `FilesScreen.appearanceOf` · A6, F1, F2 | `wholeGraphemesAndVisibleControls`, `directionAndZeroWidthAreVisible`, `linesAddNothingToTheName`, `preservesBytesEvenWhenLabelsCollide`, `linksUseFinalNameButShowFirstHop`. Medida injetada da linha inteira, cortes por grafema, extensão preservada quando cabe. | Mac para fonte real, ícones, maior Dynamic Type e auditoria de rótulos, alvos e contraste. Aparelho para leitura integral pelo VoiceOver. |
| P-099 | `ListingMetadataTest`, `SftpRemoteFiles.fileEntry`, `FilesScreen.EntrySecondLine` · A6, F1 | `metadataInSuppliedZone`, `sizesAndRefusalRounding`, `linksUseFinalNameButShowFirstHop`. Sem tamanho, arquivo mostra 0 B. Sem data, traço. Pasta omite tamanho. Link descreve o primeiro salto ou seu estado. | Mac para largura e segunda linha. Aparelho para troca de fuso com a tela aberta. |
| P-109 | `RemoteFilesTest.openActionFollowsTheExtensionInEitherCase`, `RemotePath.extensionDotOf`, `FilesScreen` · S1, F2 | `actionsByLastExtension` e `linksUseFinalNameButShowFirstHop` conferem a intenção pelo nome final e distinguem destinos ausentes ou cíclicos dos inacessíveis ou desconhecidos. | Mac para o alerta de tipo não suportado e destinos integrados. Aparelho para toque e leitura. |

Em `FilesScreen.kt`, a lista sem linhas já recebe o título de pasta vazia. Apenas a frase complementar depende de mostrar ocultos. A seção 6 do design condiciona o próprio título. A tela pode distinguir ambos com `rows.isEmpty` e `isKnownEmpty`. A ação segue o tipo que a linha anuncia. Revalidar o destino ao tocar, verificar o limite do editor e abrir os visualizadores pertencem às fatias seguintes.

## Ordem e reprodução

No Swift 6.2.4 para Linux, o ensaio abaixo devolveu `1`, `0` e `0`, respectivamente. Na ordem final do Android, os três resultados são `-1`, `1` e `-1`. O último par empata também na chave primária do Android e se resolve pelo texto exato.

```swift
import Foundation
let a = "1" + String(repeating: "0", count: 254)
let b = "2" + String(repeating: "0", count: 253)
for (x, y) in [("9", "1𝟎"), (a, b), ("007.txt", "7.txt")] {
    print(x.compare(y, options: [.numeric, .diacriticInsensitive, .caseInsensitive],
                    locale: Locale(identifier: "pt_BR")).rawValue)
}
```

[ExportOrder.java](ExportOrder.java) extrai do mesmo ICU4J 79.1 do Android os pesos primários pt-BR, as contrações contíguas e os zeros das séries decimais. A [licença Unicode-3.0](LICENSE-Unicode.txt) acompanha os dados. O JAR e o JDK servem apenas para regeneração. O pacote Swift não tem dependências externas. A tabela embutida em `OrderData.swift` ocupa 171.875 bytes de fonte e dispensa arquivos em tempo de execução. A geração usa uma API interna do ICU4J, por isso confere a versão e exige nova comparação ao atualizar.

Cada intervalo guarda os pesos de seu primeiro escalar. O último peso cresce de um em um até o próximo intervalo. Os dados incluem expansões e pesos nulos. O gerador usa diferenças de posição e de peso, inteiros de comprimento variável e Base64. A chave de cada nome substitui sequências decimais pelo marcador numérico, comprimento significativo e dígitos, sem converter a sequência em inteiro. Seguem o desempate UTF-16 do Kotlin e, para textos decodificados idênticos, os bytes sem alteração. `FileLabel` nunca é a identidade.

Ensaio adicional no Linux com JDK 21 e `getCollationKey` seguido de `String.compareTo` como referência. A ordem coincidiu nas 16.701 entradas entregues em ordem inversa, incluindo contrações, as 770 casas decimais Unicode, amostras de escalares com sufixos numéricos e empates. Isso cobre os vetores ensaiados. Não há demonstração de equivalência para toda combinação contextual de escalares.

Para reproduzir os dados, use o artefato `com.ibm.icu:icu4j:79.1` do cache do Gradle a partir da raiz do repositório.

```sh
jar=$(echo ~/.gradle/caches/modules-2/files-2.1/com.ibm.icu/icu4j/79.1/*/icu4j-79.1.jar)
echo "28b292e60d0d00c496bae88a15b2615f89f781be13670aeac9dc90f189570e07  $jar" | sha256sum -c -
java -cp "$jar" contracts/FileListing/ExportOrder.java | cmp - ios/Packages/FileListing/Sources/FileListing/OrderData.swift
```

## Testes e custo

```sh
swift test --package-path ios/Packages/FileListing -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
swift test --package-path ios/Packages/FileListing -j 2 -c release --filter tenThousandEntries
```

Em Linux x86_64, Swift 6.2.4, a execução isolada em release levou **86,7 ms** para produzir e ordenar 10 mil linhas com nomes `relatórioN.txt`, permutados por multiplicação por 7.919 módulo 10 mil. O relógio inclui a primeira carga da tabela, exclui a preparação da entrada e a conferência das 10 mil posições. É uma medida local, sem meta de desempenho no aparelho.
