// Local Qwen3-ASR inference. The only audio interface is framed PCM on stdin.
// One speech turn per request, 16 kHz mono. No filesystem audio or network I/O.
#include <mlx/mlx.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <string>
#include <unordered_map>
#include <vector>

namespace mx = mlx::core;
using mx::array;
using std::string;
using std::vector;

namespace {
constexpr int sampleRate = 16000;
constexpr int bands = 128;
constexpr int fftSize = 400;
constexpr int bins = fftSize / 2 + 1;
constexpr int hop = 160;
constexpr int maxSamples = sampleRate * 14;

// Slaney-normalized triangular filters on the 0–8 kHz analysis band.
array melBank() {
    vector<float> bank(bins * bands);
    double edges[bands + 2];
    for (int i = 0; i < bands + 2; ++i) {
        const double step = std::log(6.4) / 27;
        double mel = i * (15 + std::log(8.0) / step) / (bands + 1);
        edges[i] = mel < 15 ? mel * (1000.0 / 15) : 1000 * std::exp((mel - 15) * step);
    }
    for (int j = 0; j < bins; ++j) {
        double hz = j * sampleRate / fftSize;
        for (int i = 0; i < bands; ++i) {
            auto lo = edges[i], center = edges[i+1], hi = edges[i+2];
            double slope = std::min((hz-lo)/(center-lo), (hi-hz)/(hi-center));
            bank[j*bands+i] = std::max(0.0, slope) * 2 / (hi-lo);
        }
    }
    return array(bank.begin(), {bins, bands});
}

array features(const vector<int16_t>& pcm, const array& bank) {
    int frames = int(pcm.size()) / hop;
    vector<float> values(frames * fftSize);
    float window[fftSize];
    for (int k = 0; k < fftSize; ++k)
        window[k] = (0.5 - 0.5 * std::cos(2 * M_PI * k / fftSize)) / 32768;
    for (int j = 0; j < frames; ++j) {
        for (int k = 0; k < fftSize; ++k) {
            int offset = std::abs(j * hop + k - fftSize / 2);
            if (offset >= int(pcm.size())) offset = 2 * int(pcm.size()) - 2 - offset;
            values[j * fftSize + k] = pcm[offset] * window[k];
        }
    }
    auto power = mx::square(mx::abs(mx::fft::rfft(array(values.begin(), {frames, fftSize}))));
    auto logMel = mx::log10(mx::maximum(mx::matmul(power, bank), array(1e-10f)));
    return mx::astype((mx::maximum(logMel, mx::max(logMel) - 8) + 4) * 0.25f, mx::bfloat16);
}

array gelu(const array& x) {
    return x * (mx::erf(x * 0.70710678f) + 1) * 0.5f;
}

struct Recognizer {
    std::unordered_map<string, array> params;
    array bank = melBank();
    vector<string> tokens;
    int width, layers;

    explicit Recognizer(const string& path) : params(mx::load_safetensors(path + "/model.safetensors").first) {
        width = get("audio_tower.conv_out.weight").shape(0);
        if (width != 896 && width != 1024) throw std::runtime_error("Unexpected model");
        layers = width == 896 ? 18 : 24;
        std::ifstream vocab(path + "/tokens.bin", std::ios::binary);
        for (int i = 0; i < 151643; ++i) {
            uint16_t n;
            if (!vocab.read(reinterpret_cast<char*>(&n), sizeof n) || n > 1024)
                throw std::runtime_error("Invalid vocabulary");
            string token(n, 0);
            if (!vocab.read(token.data(), n)) throw std::runtime_error("Incomplete vocabulary");
            tokens.push_back(std::move(token));
        }
    }
    const array& get(const string& name) const { return params.at(name); }

    array encode(const array& mel) const {
        const int frames = mel.shape(0), chunks = (frames + 99) / 100;
        int count = (chunks - 1) * 13 + ((frames - 1) % 100) / 8 + 1;
        const string tower = "audio_tower.";
        auto linear = [&](const array& x, const string& key) {
            return mx::matmul(x, mx::transpose(get(key+".weight"))) + get(key+".bias");
        };
        auto norm = [&](const array& x, const string& key) {
            return mx::fast::layer_norm(x, get(key+".weight"), get(key+".bias"), 1e-5f);
        };
        auto padded = mx::concatenate({mel, mx::zeros({chunks*100 - frames, bands}, mel.dtype())}, 0);
        auto x = mx::swapaxes(mx::reshape(padded, {chunks, 100, bands, 1}), 1, 2);
        for (int i = 1; i <= 3; ++i) {
            string key = tower + "conv2d" + std::to_string(i);
            x = gelu(mx::conv2d(x, get(key+".weight"), {2,2}, {1,1}) + get(key+".bias"));
        }
        x = mx::reshape(mx::transpose(x, {0,2,3,1}), {chunks*13, 7680});
        x = mx::matmul(mx::slice(x, {0,0}, {count,7680}), mx::transpose(get(tower+"conv_out.weight")));
        vector<float> pos(count*width);
        for (int i = 0; i < width/2; ++i) {
            double frequency = std::pow(10000., -double(i)/(width/2-1));
            for (int j = 0; j < count; ++j) {
                pos[j*width+i] = std::sin((j%13) * frequency);
                pos[j*width+i+width/2] = std::cos((j%13) * frequency);
            }
        }
        x = x + mx::astype(array(pos.begin(), {count,width}), x.dtype());
        for (int l = 0; l < layers; ++l) {
            string key = tower + "layers." + std::to_string(l) + ".";
            auto h = norm(x, key+"self_attn_layer_norm");
            auto project = [&](const string& type) {
                auto y = linear(h, key+"self_attn."+type+"_proj");
                return mx::swapaxes(mx::reshape(y, {1,count,width/64,64}), 1, 2);
            };
            auto a = mx::fast::scaled_dot_product_attention(project("q"),project("k"),project("v"),0.125f);
            x = x + linear(mx::reshape(mx::swapaxes(a,1,2), {count,width}), key+"self_attn.out_proj");
            auto z = norm(x, key+"final_layer_norm");
            x = x + linear(gelu(linear(z, key+"fc1")), key+"fc2");
        }
        return linear(gelu(linear(norm(x,tower+"ln_post"), tower+"proj1")), tower+"proj2");
    }

    array embed(const array& ids) const {
        const string key = "model.embed_tokens.";
        return mx::dequantize(mx::take(get(key+"weight"),ids,0), mx::take(get(key+"scales"),ids,0),
                              mx::take(get(key+"biases"),ids,0),64,4);
    }

    using Cache = vector<std::pair<array,array>>;
    array decode(array x, Cache& kv, int offset) const {
        int len = x.shape(0);
        auto norm = [&](const array& input, const string& key) {
            return mx::fast::rms_norm(input, get(key+".weight"), 1e-6f);
        };
        auto proj = [&](const array& input, const string& key) {
            return mx::quantized_matmul(input,get(key+".weight"),get(key+".scales"),get(key+".biases"),true,64,4);
        };
        for (int i = 0; i < 28; ++i) {
            string layer = "model.layers."+std::to_string(i)+".";
            string att = layer+"self_attn.";
            auto h = norm(x, layer+"input_layernorm");
            auto heads = [&](const string& type) {
                auto y = proj(h,att+type+"_proj");
                y = mx::swapaxes(mx::reshape(y,{1,len,-1,128}),1,2);
                if (type == "v") return y;
                return mx::fast::rope(norm(y,att+type+"_norm"),128,false,1000000.f,1.f,offset);
            };
            auto k = heads("k"), v = heads("v");
            if (offset == 0) kv.emplace_back(k,v);
            else {
                k = mx::concatenate({kv[i].first,k},2);
                v = mx::concatenate({kv[i].second,v},2);
                kv[i] = {k,v};
            }
            auto a = mx::fast::scaled_dot_product_attention(heads("q"),k,v,1.f/std::sqrt(128.f),
                                                            -1, len > 1 ? "causal" : "");
            x = x + proj(mx::reshape(mx::swapaxes(a,1,2), {len,2048}), att+"o_proj");
            auto z = norm(x, layer+"post_attention_layernorm");
            string mlp = layer+"mlp.";
            auto gate = proj(z,mlp+"gate_proj");
            x = x + proj(mx::sigmoid(gate) * gate * proj(z,mlp+"up_proj"), mlp+"down_proj");
        }
        auto last = mx::reshape(mx::take(x,len-1,0),{1,-1});
        return mx::argmax(proj(norm(last,"model.norm"),"model.embed_tokens"),-1);
    }

    string transcribe(const vector<int16_t>& pcm) const {
        auto speech = encode(features(pcm,bank));
        // Empty system context and automatic language selection.
        auto before = embed(array({151644,8948,198,151645,198,151644,872,198,151669}));
        auto after = embed(array({151670,151645,198,151644,77091,198}));
        auto prompt = mx::concatenate({before,speech,after},0);
        Cache kv;
        auto token = decode(prompt,kv,0);
        mx::async_eval({token});
        string text;
        bool started = false;
        int limit = std::min(150, 24 + int(pcm.size()) / 1200);
        for (int n = 0; n < limit; ++n) {
            auto next = decode(embed(token),kv,prompt.shape(0)+n);
            mx::async_eval({next});
            auto id = token.item<uint32_t>();
            if (id == 151645 || id == 151643) return text;
            if (id == 151704) started = true;
            else if (started && id < tokens.size()) text.append(tokens[id]);
            token = next;
        }
        return {}; // A run-away generation must not displace a complete Apple result.
    }
};
} // namespace

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    try {
        mx::set_cache_limit(192 * 1024 * 1024);
        Recognizer recognizer(argv[1]);
        uint32_t n;
        while (fread(&n,sizeof n,1,stdin) == 1) {
            if (n < 800 || n > maxSamples) return 3;
            vector<int16_t> pcm(n);
            if (fread(pcm.data(), sizeof(int16_t), n, stdin) != n) return 4;
            string output = recognizer.transcribe(pcm);
            uint32_t bytes = uint32_t(output.size());
            if (fwrite(&bytes,sizeof bytes,1,stdout)!=1 ||
                fwrite(output.data(),1,bytes,stdout)!=bytes || fflush(stdout)) return 5;
        }
    } catch (const std::exception& e) {
        fprintf(stderr, "CaptionASR: %s\n",e.what());
        return 6;
    }
    return 0;
}
