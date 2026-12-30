// Run only when updating ICU4J. See README.md for the pinned jar and command.
import com.ibm.icu.lang.UCharacter;
import com.ibm.icu.text.Collator;
import com.ibm.icu.text.RuleBasedCollator;
import com.ibm.icu.text.UnicodeSet;
import com.ibm.icu.util.ULocale;
import com.ibm.icu.util.VersionInfo;
import java.util.Arrays;
import java.util.TreeMap;
import java.io.ByteArrayOutputStream;
import java.util.Base64;

class ExportOrder {
    static final RuleBasedCollator collator =
        (RuleBasedCollator) Collator.getInstance(ULocale.forLanguageTag("pt-BR"));
    static final TreeMap<Long, Integer> ranks = new TreeMap<>();

    // ICU4J internal API confined to this exporter. Keep only the primary level.
    @SuppressWarnings("deprecation")
    static long[] primaries(String text) {
        long[] ces = collator.internalGetCEs(text);
        int n = 0;
        for (long ce : ces) {
            long weight = ce >>> 32;
            if (weight != 0) ces[n++] = weight;
        }
        return Arrays.copyOf(ces, n);
    }

    static int[] key(String text) {
        return Arrays.stream(primaries(text)).mapToInt(ranks::get).toArray();
    }

    static final ByteArrayOutputStream data = new ByteArrayOutputStream();
    static int previousWeight;

    // Unsigned LEB128. The differences between adjacent ranks are usually small.
    static void put(int value) {
        while (value >= 128) {
            data.write(128 | (value & 127));
            value >>>= 7;
        }
        data.write(value);
    }

    static void weights(int[] key) {
        put(key.length);
        for (int weight : key) {
            int delta = weight - previousWeight;
            put((delta << 1) ^ (delta >> 31));
            previousWeight = weight;
        }
    }

    // One range when only the last primary advances by one per scalar.
    static boolean follows(int[] start, int[] next, int distance) {
        int last = start.length - 1;
        if (last < 0) return next.length == 0;
        return next.length == start.length && next[last] == start[last] + distance
            && Arrays.equals(start, 0, last, next, 0, last);
    }

    public static void main(String[] args) throws Exception {
        if (!VersionInfo.ICU_VERSION.equals(VersionInfo.getInstance(79, 1))) throw new IllegalStateException();
        collator.setStrength(Collator.PRIMARY);
        collator.setNumericCollation(true);
        var contractions = new UnicodeSet();
        collator.getContractionsAndExpansions(contractions, null, false);
        for (int c = 0; c <= Character.MAX_CODE_POINT; c++) {
            for (long w : primaries(Character.toString(c))) ranks.put(w, 0);
        }
        for (String s : contractions) {
            for (long w : primaries(s)) ranks.put(w, 0);
        }
        int rank = 0;
        for (var entry : ranks.entrySet()) entry.setValue(++rank);

        System.out.println("// ICU4J 79.1, pt-BR, primary. Unicode-3.0. See contracts/FileListing/ExportOrder.java.");
        System.out.println("let numericWeight = " + key("0")[0]);
        for (int c = 0; c <= Character.MAX_CODE_POINT; c++) {
            if (UCharacter.isDigit(c) && UCharacter.digit(c, 10) == 0) put(c);
        }
        put(0);

        int previous = -1;
        for (int first = 0; first <= Character.MAX_CODE_POINT;) {
            int[] start = key(Character.toString(first));
            int end = first + 1;
            while (end <= Character.MAX_CODE_POINT && follows(start, key(Character.toString(end)), end - first)) end++;
            put(first - previous);
            weights(start);
            previous = first;
            first = end;
        }
        put(0);

        for (String s : contractions) {
            int[] scalars = s.codePoints().toArray();
            if (scalars.length < 2) continue;
            int[] combined = key(s);
            int[] separate = s.codePoints().flatMap(c -> Arrays.stream(key(Character.toString(c)))).toArray();
            if (Arrays.equals(combined, separate)) continue;
            put(scalars.length);
            for (int c : scalars) put(c);
            weights(combined);
        }
        put(0);
        System.out.println("let primaryData = \"\"\"");
        System.out.println(Base64.getMimeEncoder(120, new byte[]{10}).encodeToString(data.toByteArray()));
        System.out.println("\"\"\"");
    }
}
