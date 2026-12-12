package com.passagesapp.passages_aggregation_app;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtException;
import ai.onnxruntime.OrtSession;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** BGE-small-zh-v1.5. Called serially on a background thread, never on the UI thread. */
public final class BgeEncoder implements AutoCloseable {
    private final OrtEnvironment env = OrtEnvironment.getEnvironment();
    private final OrtSession session;
    private final Map<String, Integer> vocab = new HashMap<>();
    private static final int WINDOW = 510;

    public BgeEncoder(ByteBuffer model, InputStream vocabulary) throws IOException, OrtException {
        try (BufferedReader reader = new BufferedReader(
                new InputStreamReader(vocabulary, StandardCharsets.UTF_8))) {
            int index = 0;
            String line;
            while ((line = reader.readLine()) != null) vocab.put(line, index++);
            if (index != 21128 || !Integer.valueOf(101).equals(vocab.get("[CLS]"))) {
                throw new IOException("Unexpected BGE vocabulary");
            }
        }
        try (OrtSession.SessionOptions options = new OrtSession.SessionOptions()) {
            options.setIntraOpNumThreads(2);
            options.setInterOpNumThreads(1);
            session = env.createSession(model, options);
        }
    }

    // The bundled tokenizer uses case-sensitive BERT WordPiece and separates Han characters.
    private void wordPiece(String word, List<Integer> ids) {
        if (word.isEmpty()) return;
        final int start = ids.size();
        int pos = 0;
        while (pos < word.length()) {
            int end = Math.min(word.length(), pos + 100);
            Integer id = null;
            while (end > pos) {
                id = vocab.get((pos == 0 ? "" : "##") + word.substring(pos, end));
                if (id != null) break;
                end--;
            }
            if (id == null || word.length() > 100) {
                ids.subList(start, ids.size()).clear();
                ids.add(100);
                return;
            }
            ids.add(id);
            pos = end;
        }
    }

    private List<Integer> tokenize(String text) {
        List<Integer> ids = new ArrayList<>();
        int start = 0;
        for (int i = 0; i < text.length();) {
            int cp = text.codePointAt(i);
            int next = i + Character.charCount(cp);
            boolean space = Character.isWhitespace(cp) || Character.isSpaceChar(cp)
                    || Character.isISOControl(cp) || cp == 0xfffd;
            if (space || Character.isIdeographic(cp) || !Character.isLetterOrDigit(cp)) {
                if (start < i) wordPiece(text.substring(start, i), ids);
                if (!space) wordPiece(text.substring(i, next), ids);
                start = next;
            }
            i = next;
        }
        if (start < text.length()) wordPiece(text.substring(start), ids);
        return ids;
    }

    public double[] encode(String text) throws OrtException {
        List<Integer> ids = tokenize(text);
        // Bound mobile CPU cost for long originals while covering beginning, middle and end.
        int windows = Math.min(3, Math.max(1, (ids.size() + WINDOW - 1) / WINDOW));
        int size = Math.min(WINDOW, (ids.size() + windows - 1) / windows);
        double[] vector = new double[512];
        for (int w = 0; w < windows; w++) {
            int start = windows == 1 ? 0 : w * (ids.size() - size) / (windows - 1);
            long[][] input = new long[1][size + 2];
            input[0][0] = 101;
            for (int j = 0; j < size; j++) input[0][j + 1] = ids.get(start + j);
            input[0][size + 1] = 102;
            long[][] mask = new long[1][size + 2];
            Arrays.fill(mask[0], 1L);
            try (OnnxTensor tokens = OnnxTensor.createTensor(env, input);
                 OnnxTensor attention = OnnxTensor.createTensor(env, mask);
                 OnnxTensor types = OnnxTensor.createTensor(env, new long[1][size + 2])) {
                Map<String, OnnxTensor> feeds = new HashMap<>();
                feeds.put("input_ids", tokens);
                feeds.put("attention_mask", attention);
                feeds.put("token_type_ids", types);
                try (OrtSession.Result outputs = session.run(feeds)) {
                    float[] cls = new float[vector.length];
                    ((OnnxTensor) outputs.get(0)).getFloatBuffer().get(cls);
                    double norm = 0;
                    for (float x : cls) norm += x * x;
                    norm = Math.sqrt(norm);
                    if (!(norm > 0)) throw new IllegalStateException("Empty embedding");
                    for (int i = 0; i < vector.length; i++) vector[i] += cls[i] / norm;
                }
            }
        }
        double norm = 0;
        for (double x : vector) norm += x * x;
        norm = Math.sqrt(norm);
        for (int i = 0; i < vector.length; i++) vector[i] /= norm;
        return vector;
    }

    @Override public void close() throws OrtException { session.close(); }
}
