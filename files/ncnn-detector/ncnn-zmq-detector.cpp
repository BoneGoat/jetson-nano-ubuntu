// Object detector for Frigate's "zmq" detector type, running YOLO11n through ncnn on the Nano's GPU (Vulkan).
//
// Protocol (frigate/detectors/plugins/zmq_ipc.py, REQ/REP):
//   handshake  : [ {"model_request":true,"model_name":..} ]  -> [ {"model_available":true,"model_loaded":true} ]
//                [ {"model_data":true,...}, <bytes> ]         -> [ {"model_saved":true,"model_loaded":true} ]  (bytes ignored)
//   inference  : [ {"shape":[1,H,W,3],"dtype":"uint8",...}, <uint8 NHWC RGB bytes> ]
//                -> one frame, float32[20][6] = {class_id, score, ymin, xmin, ymax, xmax} (coordinates 0..1), zero padded
// The model is loaded from disk here; Frigate's model.path only provides the name and is never used for inference.
//
// usage: ncnn-zmq-detector [--endpoint tcp://*:5555] [--model yolo11n.ncnn] [--size 320] [--threshold 0.3] [--cpu]
#include <zmq.h>
#include <nlohmann/json.hpp>
#include <net.h>
#include <gpu.h>
#include <algorithm>
#include <chrono>
#include <cfloat>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using json = nlohmann::json;
struct Obj { float x0, y0, x1, y1; int label; float prob; };

static float sigmoid(float x) { return 1.f / (1.f + std::exp(-x)); }

static void decode(const ncnn::Mat& pred, int W, int H, float thr, std::vector<Obj>& out)
{
    const int strides[3] = {8, 16, 32};
    const int reg = 16;
    int row = 0;
    for (int si = 0; si < 3; si++) {
        const int s = strides[si], gx = W / s, gy = H / s;
        for (int y = 0; y < gy; y++) for (int x = 0; x < gx; x++, row++) {
            const float* p = pred.row(row);
            const int ncls = pred.w - reg * 4;
            int label = 0; float best = -FLT_MAX;
            for (int k = 0; k < ncls; k++) if (p[reg * 4 + k] > best) { best = p[reg * 4 + k]; label = k; }
            const float score = sigmoid(best);
            if (score < thr) continue;
            float ltrb[4];
            for (int k = 0; k < 4; k++) {            // softmax over the 16 distribution bins, then the expectation
                const float* d = p + k * reg; float m = -FLT_MAX, sum = 0, e = 0;
                for (int l = 0; l < reg; l++) m = std::max(m, d[l]);
                for (int l = 0; l < reg; l++) { float v = std::exp(d[l] - m); sum += v; e += l * v; }
                ltrb[k] = e / sum * s;
            }
            const float cx = (x + 0.5f) * s, cy = (y + 0.5f) * s;
            out.push_back({cx - ltrb[0], cy - ltrb[1], cx + ltrb[2], cy + ltrb[3], label, score});
        }
    }
}

static void nms(std::vector<Obj>& v, float thr)
{
    std::sort(v.begin(), v.end(), [](const Obj& a, const Obj& b) { return a.prob > b.prob; });
    std::vector<Obj> keep;
    for (const Obj& o : v) {
        bool ok = true;
        for (const Obj& k : keep) {
            if (k.label != o.label) continue;
            float iw = std::min(k.x1, o.x1) - std::max(k.x0, o.x0), ih = std::min(k.y1, o.y1) - std::max(k.y0, o.y0);
            if (iw <= 0 || ih <= 0) continue;
            float inter = iw * ih, uni = (k.x1 - k.x0) * (k.y1 - k.y0) + (o.x1 - o.x0) * (o.y1 - o.y0) - inter;
            if (inter / uni > thr) { ok = false; break; }
        }
        if (ok) keep.push_back(o);
    }
    v.swap(keep);
}

static void reply(void* sock, const void* data, size_t n) { zmq_send(sock, data, n, 0); }
static void reply_json(void* sock, const json& j) { std::string s = j.dump(); reply(sock, s.data(), s.size()); }

int main(int argc, char** argv)
{
    std::string endpoint = "tcp://*:5555", model = "yolo11n.ncnn";
    int size = 320; float thr = 0.3f; bool cpu = false;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--endpoint" && i + 1 < argc) endpoint = argv[++i];
        else if (a == "--model" && i + 1 < argc) model = argv[++i];
        else if (a == "--size" && i + 1 < argc) size = atoi(argv[++i]);
        else if (a == "--threshold" && i + 1 < argc) thr = atof(argv[++i]);
        else if (a == "--cpu") cpu = true;
        else { fprintf(stderr, "unknown argument %s\n", a.c_str()); return 2; }
    }
    // nvgpu cannot create a queue in the GPU's separate transfer-only queue family (VK_ERROR_DEVICE_LOST), so ncnn must
    // use the compute family for transfers. Needs the patched ncnn (files/ncnn-detector/ncnn-unified-queue.patch).
    setenv("NCNN_FORCE_UNIFIED_QUEUE", "1", 0);
    if (!cpu) setenv("VK_LOADER_DRIVERS_SELECT", "*nvidia*", 0);   // never pick llvmpipe

    ncnn::Net net;
    net.opt.use_vulkan_compute = !cpu && ncnn::get_gpu_count() > 0;
    net.opt.num_threads = 2;
    if (net.load_param((model + ".param").c_str()) || net.load_model((model + ".bin").c_str())) {
        fprintf(stderr, "cannot load %s.param/.bin\n", model.c_str()); return 1;
    }
    fprintf(stderr, "model %s, input %dx%d, %s, threshold %.2f\n", model.c_str(), size, size,
            net.opt.use_vulkan_compute ? "Vulkan GPU" : "CPU", thr);

    void* ctx = zmq_ctx_new();
    void* sock = zmq_socket(ctx, ZMQ_REP);
    if (zmq_bind(sock, endpoint.c_str())) { fprintf(stderr, "bind %s: %s\n", endpoint.c_str(), zmq_strerror(zmq_errno())); return 1; }
    fprintf(stderr, "listening on %s\n", endpoint.c_str());

    long n = 0; double tsum = 0; auto tlog = std::chrono::steady_clock::now();
    for (;;) {
        std::vector<std::vector<unsigned char>> frames;
        int more = 1;
        while (more) {
            zmq_msg_t m; zmq_msg_init(&m);
            if (zmq_msg_recv(&m, sock, 0) < 0) { zmq_msg_close(&m); return 1; }
            frames.emplace_back((unsigned char*)zmq_msg_data(&m), (unsigned char*)zmq_msg_data(&m) + zmq_msg_size(&m));
            more = zmq_msg_more(&m); zmq_msg_close(&m);
        }
        json h = json::parse(frames[0].begin(), frames[0].end(), nullptr, false);
        float res[20][6]; memset(res, 0, sizeof res);
        if (h.is_discarded()) { reply(sock, res, sizeof res); continue; }
        if (h.contains("model_request")) { reply_json(sock, {{"model_available", true}, {"model_loaded", true}, {"input_transform_offload", false}}); continue; }
        if (h.contains("model_data")) { reply_json(sock, {{"model_saved", true}, {"model_loaded", true}}); continue; }
        if (frames.size() < 2 || !h.contains("shape") || h["dtype"] != "uint8" || h["shape"].size() != 4 || h["shape"][3] != 3) {
            static bool warned; if (!warned) { warned = true; fprintf(stderr, "unsupported request (need uint8 NHWC RGB): %s\n", frames[0].empty() ? "" : h.dump().c_str()); }
            reply(sock, res, sizeof res); continue;
        }
        const int ih = h["shape"][1], iw = h["shape"][2];
        if ((size_t)ih * iw * 3 != frames[1].size()) { reply(sock, res, sizeof res); continue; }

        auto t0 = std::chrono::steady_clock::now();
        ncnn::Mat in = ncnn::Mat::from_pixels_resize(frames[1].data(), ncnn::Mat::PIXEL_RGB, iw, ih, size, size);
        const float norm[3] = {1 / 255.f, 1 / 255.f, 1 / 255.f};
        in.substract_mean_normalize(0, norm);
        ncnn::Extractor ex = net.create_extractor();
        ex.input("in0", in);
        ncnn::Mat out; ex.extract("out0", out);
        std::vector<Obj> objs; decode(out, size, size, thr, objs); nms(objs, 0.45f);
        for (size_t i = 0; i < objs.size() && i < 20; i++) {
            const Obj& o = objs[i];
            auto cl = [](float v) { return std::min(1.f, std::max(0.f, v)); };
            res[i][0] = o.label; res[i][1] = o.prob;
            res[i][2] = cl(o.y0 / size); res[i][3] = cl(o.x0 / size); res[i][4] = cl(o.y1 / size); res[i][5] = cl(o.x1 / size);
        }
        reply(sock, res, sizeof res);
        double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        n++; tsum += ms;
        auto now = std::chrono::steady_clock::now();
        if (std::chrono::duration<double>(now - tlog).count() > 30) {
            fprintf(stderr, "%ld frames, mean %.1f ms\n", n, tsum / n); tlog = now;
        }
    }
}
