import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.charset.StandardCharsets;
import quickfix.DataDictionary;
import quickfix.Message;

/** Synthetic FIX 4.4 test cases. Run only through verify.py; no network sessions. */
public final class QuickFixProbe {
    private static final byte[] DATA = {65, 1, 66, 0, 1, (byte) 128, (byte) 255, 61, 1};

    public static void main(String[] args) throws Exception {
        var dict = new DataDictionary("FIX44.xml");
        for (int tag : new int[] {96, 355}) {
            boolean logon = tag == 96;
            var type = logon ? "A" : "5";
            var bytes = logon ? DATA : new byte[] {65, 1, 66, 0, 1, (byte) 0xc3, (byte) 0xa9, 61, 1};
            var payload = new String(bytes, StandardCharsets.ISO_8859_1);
            if (args[0].equals("generate")) {
                var msg = new Message();
                var header = msg.getHeader();
                header.setString(8, "FIX.4.4");
                header.setString(35, type);
                header.setString(49, "SENDER");
                header.setString(56, "TARGET");
                header.setInt(34, 6);
                header.setString(52, "20261212-09:30:00");
                if (logon) {
                    msg.setInt(98, 0);
                    msg.setInt(108, 30);
                    msg.setString(141, "N");
                } else {
                    header.setString(347, "UTF-8");
                    msg.setString(58, "test");
                }
                msg.setInt(tag - 1, bytes.length);
                msg.setString(tag, payload);
                Files.writeString(Path.of(tag + ".in"), msg.toString(), StandardCharsets.ISO_8859_1);
            } else {
                var text = Files.readString(Path.of(tag + ".out"), StandardCharsets.ISO_8859_1);
                var received = new Message(text, dict, true);
                dict.validate(received);
                if (!received.getHeader().getString(35).equals(type) || received.getHeader().getInt(34) != 7
                        || !received.getString(tag).equals(payload) || received.getInt(tag - 1) != bytes.length
                        || (logon && !received.getString(141).equals("N"))) {
                    throw new AssertionError("wrong field or payload: " + tag);
                }
                System.out.println("QuickFIX/J validated MoonFIX output: " + type + " tag=" + tag + " seq=7");
            }
        }
    }
}
