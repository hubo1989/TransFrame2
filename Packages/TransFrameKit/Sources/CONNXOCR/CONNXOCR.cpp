#include "CONNXOCR.h"

#define ORT_API_MANUAL_INIT
#include "vendor/onnxruntime/onnxruntime_cxx_api.h"

#include <dlfcn.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <utility>
#include <vector>

struct CONNXOCRSession {
    Ort::Env env;
    Ort::MemoryInfo memory_info;
    std::unique_ptr<Ort::Session> det_session;
    std::unique_ptr<Ort::Session> rec_session;
    std::string det_input_name;
    std::string det_output_name;
    std::string rec_input_name;
    std::string rec_output_name;
    std::vector<std::string> keys;

    CONNXOCRSession()
        : env(ORT_LOGGING_LEVEL_WARNING, "TransFrameOCR"),
          memory_info(Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)) {}
};

namespace {

char *dup_cstr(const std::string &s) {
    char *p = static_cast<char *>(std::malloc(s.size() + 1));
    if (p) {
        std::memcpy(p, s.c_str(), s.size() + 1);
    }
    return p;
}

void set_error(char **error_out, const std::string &msg) {
    if (error_out) {
        *error_out = dup_cstr(msg);
    }
}

struct Point2f {
    float x;
    float y;
};

double cross_product(const Point2f &o, const Point2f &a, const Point2f &b) {
    return static_cast<double>(a.x - o.x) * (b.y - o.y) -
           static_cast<double>(a.y - o.y) * (b.x - o.x);
}

std::vector<Point2f> convex_hull(std::vector<Point2f> pts) {
    if (pts.size() <= 2) {
        return pts;
    }
    std::sort(pts.begin(), pts.end(), [](const Point2f &a, const Point2f &b) {
        return a.x < b.x || (a.x == b.x && a.y < b.y);
    });
    pts.erase(std::unique(pts.begin(), pts.end(), [](const Point2f &a, const Point2f &b) {
        return a.x == b.x && a.y == b.y;
    }), pts.end());
    if (pts.size() <= 2) {
        return pts;
    }

    std::vector<Point2f> hull(2 * pts.size());
    size_t k = 0;
    for (const auto &p : pts) {
        while (k >= 2 && cross_product(hull[k - 2], hull[k - 1], p) <= 0) {
            --k;
        }
        hull[k++] = p;
    }
    for (size_t i = pts.size() - 1, t = k + 1; i > 0; --i) {
        const auto &p = pts[i - 1];
        while (k >= t && cross_product(hull[k - 2], hull[k - 1], p) <= 0) {
            --k;
        }
        hull[k++] = p;
    }
    hull.resize(k - 1);
    return hull;
}

struct RotatedRect {
    float cx = 0.0f;
    float cy = 0.0f;
    float width = 0.0f;
    float height = 0.0f;
    float angle_rad = 0.0f;
};

RotatedRect min_area_rect(const std::vector<Point2f> &hull) {
    RotatedRect best;
    if (hull.empty()) {
        return best;
    }
    if (hull.size() == 1) {
        best.cx = hull[0].x;
        best.cy = hull[0].y;
        return best;
    }
    if (hull.size() == 2) {
        float dx = hull[1].x - hull[0].x;
        float dy = hull[1].y - hull[0].y;
        best.cx = 0.5f * (hull[0].x + hull[1].x);
        best.cy = 0.5f * (hull[0].y + hull[1].y);
        best.width = std::hypot(dx, dy);
        best.height = 1.0f;
        best.angle_rad = std::atan2(dy, dx);
        return best;
    }

    double best_area = std::numeric_limits<double>::max();
    const size_t n = hull.size();
    for (size_t i = 0; i < n; ++i) {
        const Point2f &p0 = hull[i];
        const Point2f &p1 = hull[(i + 1) % n];
        double dx = p1.x - p0.x;
        double dy = p1.y - p0.y;
        double len = std::hypot(dx, dy);
        if (len < 1e-6) {
            continue;
        }
        double ux = dx / len;
        double uy = dy / len;
        double vx = -uy;
        double vy = ux;

        double min_u = std::numeric_limits<double>::max();
        double max_u = std::numeric_limits<double>::lowest();
        double min_v = std::numeric_limits<double>::max();
        double max_v = std::numeric_limits<double>::lowest();

        for (const auto &p : hull) {
            double u = p.x * ux + p.y * uy;
            double v = p.x * vx + p.y * vy;
            min_u = std::min(min_u, u);
            max_u = std::max(max_u, u);
            min_v = std::min(min_v, v);
            max_v = std::max(max_v, v);
        }

        double w = max_u - min_u;
        double h = max_v - min_v;
        double area = w * h;
        if (area < best_area) {
            best_area = area;
            double cu = 0.5 * (min_u + max_u);
            double cv = 0.5 * (min_v + max_v);
            best.cx = static_cast<float>(cu * ux + cv * vx);
            best.cy = static_cast<float>(cu * uy + cv * vy);
            best.width = static_cast<float>(w);
            best.height = static_cast<float>(h);
            best.angle_rad = static_cast<float>(std::atan2(uy, ux));
        }
    }
    return best;
}

std::vector<std::string> load_keys(const char *path) {
    std::ifstream ifs(path);
    if (!ifs.is_open()) {
        return {};
    }
    std::vector<std::string> keys;
    keys.emplace_back(""); // CTC blank at index 0
    std::string line;
    while (std::getline(ifs, line)) {
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        keys.push_back(std::move(line));
    }
    keys.emplace_back(" "); // Trailing space character (PaddleOCR use_space_char=True)
    return keys;
}

} // namespace

namespace {

std::mutex g_ort_mutex;
void *g_ort_handle = nullptr;
bool g_ort_loaded = false;

} // namespace

int connx_ocr_load_runtime(const char *dylib_path, char **error_out) {
    if (!dylib_path || dylib_path[0] == '\0') {
        set_error(error_out, "ONNX Runtime library path is empty");
        return -1;
    }
    std::lock_guard<std::mutex> lock(g_ort_mutex);
    if (g_ort_loaded) {
        return 0;
    }
    void *handle = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char *err = dlerror();
        set_error(error_out, err ? err : "dlopen failed for libonnxruntime.dylib");
        return -1;
    }
    using GetApiBaseFn = const OrtApiBase *(*)(void);
    auto get_api_base = reinterpret_cast<GetApiBaseFn>(dlsym(handle, "OrtGetApiBase"));
    if (!get_api_base) {
        const char *err = dlerror();
        set_error(error_out, err ? err : "OrtGetApiBase symbol not found");
        dlclose(handle);
        return -1;
    }
    const OrtApiBase *api_base = get_api_base();
    if (!api_base) {
        set_error(error_out, "OrtGetApiBase returned null");
        dlclose(handle);
        return -1;
    }
    const OrtApi *api = api_base->GetApi(ORT_API_VERSION);
    if (!api) {
        set_error(error_out, "Incompatible ONNX Runtime API version (expected " + std::to_string(ORT_API_VERSION) + ")");
        dlclose(handle);
        return -1;
    }
    Ort::InitApi(api);
    g_ort_handle = handle;
    g_ort_loaded = true;
    return 0;
}

CONNXOCRSession *connx_ocr_create(
    const char *det_model_path,
    const char *rec_model_path,
    const char *keys_path,
    int intra_threads,
    char **error_out
) {
    if (!det_model_path || !rec_model_path || !keys_path) {
        set_error(error_out, "Model or keys path is null");
        return nullptr;
    }
    {
        std::lock_guard<std::mutex> lock(g_ort_mutex);
        if (!g_ort_loaded) {
            set_error(error_out, "ONNX Runtime library is not loaded");
            return nullptr;
        }
    }

    try {
        auto session = std::make_unique<CONNXOCRSession>();
        session->keys = load_keys(keys_path);
        if (session->keys.size() <= 2) {
            set_error(error_out, "Failed to load character dictionary");
            return nullptr;
        }

        Ort::SessionOptions opts;
        int threads = intra_threads > 0 ? intra_threads : 4;
        opts.SetIntraOpNumThreads(threads);
        opts.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);

        session->det_session = std::make_unique<Ort::Session>(session->env, det_model_path, opts);
        session->rec_session = std::make_unique<Ort::Session>(session->env, rec_model_path, opts);

        Ort::AllocatorWithDefaultOptions allocator;
        {
            auto in_name = session->det_session->GetInputNameAllocated(0, allocator);
            auto out_name = session->det_session->GetOutputNameAllocated(0, allocator);
            session->det_input_name = in_name.get();
            session->det_output_name = out_name.get();
        }
        {
            auto in_name = session->rec_session->GetInputNameAllocated(0, allocator);
            auto out_name = session->rec_session->GetOutputNameAllocated(0, allocator);
            session->rec_input_name = in_name.get();
            session->rec_output_name = out_name.get();
        }

        return session.release();
    } catch (const Ort::Exception &e) {
        set_error(error_out, e.what());
        return nullptr;
    } catch (const std::exception &e) {
        set_error(error_out, e.what());
        return nullptr;
    }
}

void connx_ocr_destroy(CONNXOCRSession *session) {
    delete session;
}

int connx_ocr_detect(
    CONNXOCRSession *session,
    const float *chw_data,
    int height,
    int width,
    float thresh,
    float box_thresh,
    float unclip_ratio,
    int max_candidates,
    CONNXOCRDetResult *out_result,
    char **error_out
) {
    if (!session || !chw_data || !out_result || height <= 0 || width <= 0) {
        set_error(error_out, "Invalid arguments to connx_ocr_detect");
        return -1;
    }

    out_result->boxes = nullptr;
    out_result->count = 0;

    try {
        std::array<int64_t, 4> input_shape{1, 3, height, width};
        size_t input_count = static_cast<size_t>(3) * height * width;
        Ort::Value input_tensor = Ort::Value::CreateTensor<float>(
            session->memory_info,
            const_cast<float *>(chw_data),
            input_count,
            input_shape.data(),
            input_shape.size()
        );

        const char *input_names[] = {session->det_input_name.c_str()};
        const char *output_names[] = {session->det_output_name.c_str()};
        auto outputs = session->det_session->Run(
            Ort::RunOptions{nullptr},
            input_names,
            &input_tensor,
            1,
            output_names,
            1
        );

        const float *prob = outputs[0].GetTensorData<float>();
        const int total_pixels = height * width;
        std::vector<uint8_t> bitmap(static_cast<size_t>(total_pixels), 0);
        for (int i = 0; i < total_pixels; ++i) {
            if (prob[i] > thresh) {
                bitmap[i] = 1;
            }
        }

        std::vector<uint8_t> visited(static_cast<size_t>(total_pixels), 0);
        std::vector<CONNXOCRBox> candidates;
        std::vector<int> stack;
        stack.reserve(1024);

        const int dx8[8] = {-1, 0, 1, -1, 1, -1, 0, 1};
        const int dy8[8] = {-1, -1, -1, 0, 0, 1, 1, 1};

        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                int idx = y * width + x;
                if (bitmap[idx] == 0 || visited[idx] != 0) {
                    continue;
                }

                visited[idx] = 1;
                stack.clear();
                stack.push_back(idx);

                int min_x = x, max_x = x;
                int min_y = y, max_y = y;
                double prob_sum = 0.0;
                int pixel_count = 0;
                std::vector<Point2f> boundary;

                size_t cursor = 0;
                while (cursor < stack.size()) {
                    int cur = stack[cursor++];
                    int cy = cur / width;
                    int cx = cur % width;
                    min_x = std::min(min_x, cx);
                    max_x = std::max(max_x, cx);
                    min_y = std::min(min_y, cy);
                    max_y = std::max(max_y, cy);
                    prob_sum += prob[cur];
                    ++pixel_count;

                    bool is_boundary = false;
                    for (int k = 0; k < 8; ++k) {
                        int nx = cx + dx8[k];
                        int ny = cy + dy8[k];
                        if (nx < 0 || nx >= width || ny < 0 || ny >= height) {
                            is_boundary = true;
                            continue;
                        }
                        int nidx = ny * width + nx;
                        if (bitmap[nidx] == 0) {
                            if (k == 1 || k == 3 || k == 4 || k == 6) {
                                is_boundary = true;
                            }
                            continue;
                        }
                        if (visited[nidx] == 0) {
                            visited[nidx] = 1;
                            stack.push_back(nidx);
                        }
                    }
                    if (is_boundary) {
                        boundary.push_back(Point2f{static_cast<float>(cx), static_cast<float>(cy)});
                    }
                }

                if (pixel_count < 4 || (max_x - min_x + 1) < 3 || (max_y - min_y + 1) < 3) {
                    continue;
                }

                float score = static_cast<float>(prob_sum / pixel_count);
                if (score < box_thresh) {
                    continue;
                }

                if (boundary.size() < 3) {
                    continue;
                }

                auto hull = convex_hull(std::move(boundary));
                RotatedRect rect = min_area_rect(hull);
                if (std::min(rect.width, rect.height) < 3.0f) {
                    continue;
                }

                // DBNet unclip: expand rotated box by distance = area * unclip_ratio / perimeter.
                float area = rect.width * rect.height;
                float perimeter = 2.0f * (rect.width + rect.height);
                float distance = perimeter > 0.0f ? (area * unclip_ratio / perimeter) : 0.0f;
                float uw = rect.width + 2.0f * distance;
                float uh = rect.height + 2.0f * distance;
                if (std::min(uw, uh) < 3.0f) {
                    continue;
                }

                float cos_a = std::cos(rect.angle_rad);
                float sin_a = std::sin(rect.angle_rad);
                float hw = 0.5f * uw;
                float hh = 0.5f * uh;

                std::array<Point2f, 4> corners{{
                    {rect.cx - hw * cos_a + hh * sin_a, rect.cy - hw * sin_a - hh * cos_a},
                    {rect.cx + hw * cos_a + hh * sin_a, rect.cy + hw * sin_a - hh * cos_a},
                    {rect.cx + hw * cos_a - hh * sin_a, rect.cy + hw * sin_a + hh * cos_a},
                    {rect.cx - hw * cos_a - hh * sin_a, rect.cy - hw * sin_a + hh * cos_a},
                }};

                float bx0 = static_cast<float>(width), by0 = static_cast<float>(height);
                float bx1 = 0.0f, by1 = 0.0f;
                CONNXOCRBox box{};
                for (int c = 0; c < 4; ++c) {
                    float px = std::clamp(corners[c].x, 0.0f, static_cast<float>(width));
                    float py = std::clamp(corners[c].y, 0.0f, static_cast<float>(height));
                    box.quad[c * 2] = px;
                    box.quad[c * 2 + 1] = py;
                    bx0 = std::min(bx0, px);
                    by0 = std::min(by0, py);
                    bx1 = std::max(bx1, px);
                    by1 = std::max(by1, py);
                }
                box.x = bx0;
                box.y = by0;
                box.width = bx1 - bx0;
                box.height = by1 - by0;
                box.angle_deg = rect.angle_rad * 180.0f / 3.14159265358979323846f;
                box.score = score;

                if (box.width >= 3.0f && box.height >= 3.0f) {
                    candidates.push_back(box);
                }
            }
        }

        if (max_candidates > 0 && candidates.size() > static_cast<size_t>(max_candidates)) {
            std::partial_sort(
                candidates.begin(),
                candidates.begin() + max_candidates,
                candidates.end(),
                [](const CONNXOCRBox &a, const CONNXOCRBox &b) { return a.score > b.score; }
            );
            candidates.resize(static_cast<size_t>(max_candidates));
        }

        std::sort(candidates.begin(), candidates.end(), [](const CONNXOCRBox &a, const CONNXOCRBox &b) {
            if (std::abs(a.y - b.y) > 8.0f) {
                return a.y < b.y;
            }
            return a.x < b.x;
        });

        if (!candidates.empty()) {
            out_result->boxes = static_cast<CONNXOCRBox *>(std::malloc(candidates.size() * sizeof(CONNXOCRBox)));
            if (!out_result->boxes) {
                set_error(error_out, "Out of memory allocating detection boxes");
                return -1;
            }
            std::memcpy(out_result->boxes, candidates.data(), candidates.size() * sizeof(CONNXOCRBox));
            out_result->count = candidates.size();
        }
        return 0;
    } catch (const Ort::Exception &e) {
        set_error(error_out, e.what());
        return -1;
    } catch (const std::exception &e) {
        set_error(error_out, e.what());
        return -1;
    }
}

void connx_ocr_free_det_result(CONNXOCRDetResult *result) {
    if (result) {
        std::free(result->boxes);
        result->boxes = nullptr;
        result->count = 0;
    }
}

int connx_ocr_recognize_batch(
    CONNXOCRSession *session,
    const float *chw_batch_data,
    int batch_size,
    int height,
    int width,
    CONNXOCRRecResult *out_result,
    char **error_out
) {
    if (!session || !chw_batch_data || !out_result || batch_size <= 0 || height <= 0 || width <= 0) {
        set_error(error_out, "Invalid arguments to connx_ocr_recognize_batch");
        return -1;
    }

    out_result->items = nullptr;
    out_result->count = 0;

    try {
        std::array<int64_t, 4> input_shape{batch_size, 3, height, width};
        size_t input_count = static_cast<size_t>(batch_size) * 3 * height * width;
        Ort::Value input_tensor = Ort::Value::CreateTensor<float>(
            session->memory_info,
            const_cast<float *>(chw_batch_data),
            input_count,
            input_shape.data(),
            input_shape.size()
        );

        const char *input_names[] = {session->rec_input_name.c_str()};
        const char *output_names[] = {session->rec_output_name.c_str()};
        auto outputs = session->rec_session->Run(
            Ort::RunOptions{nullptr},
            input_names,
            &input_tensor,
            1,
            output_names,
            1
        );

        auto type_info = outputs[0].GetTensorTypeAndShapeInfo();
        auto shape = type_info.GetShape();
        if (shape.size() != 3 || shape[0] != batch_size) {
            set_error(error_out, "Unexpected recognition output shape");
            return -1;
        }
        const int64_t time_steps = shape[1];
        const int64_t vocab_size = shape[2];
        const float *probs = outputs[0].GetTensorData<float>();

        auto *items = static_cast<CONNXOCRRecItem *>(std::calloc(static_cast<size_t>(batch_size), sizeof(CONNXOCRRecItem)));
        if (!items) {
            set_error(error_out, "Out of memory allocating recognition results");
            return -1;
        }

        const size_t keys_count = session->keys.size();
        for (int b = 0; b < batch_size; ++b) {
            std::string text;
            double score_sum = 0.0;
            int char_count = 0;
            int64_t prev_idx = 0;

            for (int64_t t = 0; t < time_steps; ++t) {
                const float *row = probs + (static_cast<int64_t>(b) * time_steps + t) * vocab_size;
                int64_t best_idx = 0;
                float best_prob = row[0];
                for (int64_t c = 1; c < vocab_size; ++c) {
                    if (row[c] > best_prob) {
                        best_prob = row[c];
                        best_idx = c;
                    }
                }
                if (best_idx != 0 && best_idx != prev_idx) {
                    if (static_cast<size_t>(best_idx) < keys_count) {
                        text += session->keys[static_cast<size_t>(best_idx)];
                    }
                    score_sum += best_prob;
                    ++char_count;
                }
                prev_idx = best_idx;
            }

            items[b].text = dup_cstr(text);
            items[b].confidence = char_count > 0 ? static_cast<float>(score_sum / char_count) : 0.0f;
        }

        out_result->items = items;
        out_result->count = static_cast<size_t>(batch_size);
        return 0;
    } catch (const Ort::Exception &e) {
        set_error(error_out, e.what());
        return -1;
    } catch (const std::exception &e) {
        set_error(error_out, e.what());
        return -1;
    }
}

void connx_ocr_free_rec_result(CONNXOCRRecResult *result) {
    if (result && result->items) {
        for (size_t i = 0; i < result->count; ++i) {
            std::free(result->items[i].text);
        }
        std::free(result->items);
        result->items = nullptr;
        result->count = 0;
    }
}

void connx_ocr_free_string(char *str) {
    std::free(str);
}
