import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.intellij.markdown.ast.ASTNode;
import org.intellij.markdown.flavours.gfm.GFMFlavourDescriptor;
import org.intellij.markdown.parser.MarkdownParser;

// Run with the same GFM parser as rememberMarkdownState. No Android app changes.
class AndroidVectors {
    static void visit(ASTNode node, List<String> types) {
        String type = node.getType().getName();
        if (!List.of("WHITE_SPACE", "EOL", "TEXT", "MARKDOWN_FILE").contains(type)) types.add(type);
        for (ASTNode child : node.getChildren()) visit(child, types);
    }

    public static void main(String[] args) throws Exception {
        var parser = new MarkdownParser(new GFMFlavourDescriptor());
        for (String line : Files.readAllLines(Path.of(args[0]))) {
            var fields = line.split("\t");
            var source = fields[1].replace("\\n", "\n").replace("\\t", "\t");
            var types = new ArrayList<String>();
            visit(parser.buildMarkdownTreeFromString(source), types);
            System.out.println(fields[0] + "\t" + String.join(" ", types));
        }
    }
}
