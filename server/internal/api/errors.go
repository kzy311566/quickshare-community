package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"

	"quickshare/server/internal/room"
)

// errorBody 统一错误响应：{"error":{"code":...,"message":...}}。
type errorBody struct {
	Error errorDetail `json:"error"`
}

type errorDetail struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

// writeJSON 输出 JSON 响应。
func writeJSON(w http.ResponseWriter, status int, v interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if v == nil {
		return
	}
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}

// writeError 输出统一错误体。
func writeError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, errorBody{Error: errorDetail{Code: code, Message: message}})
}

// writeErr 把内部错误映射成 HTTP 响应（*room.Error 走其状态码）。
func writeErr(w http.ResponseWriter, err error) {
	var re *room.Error
	if errors.As(err, &re) {
		writeError(w, re.Status, re.Code, re.Message)
		return
	}
	writeError(w, http.StatusInternalServerError, "INTERNAL", "服务端内部错误")
}

// maxJSONBody 普通 JSON 请求体上限。
const maxJSONBody = 64 << 10

// decodeJSON 解析请求体（限制大小）；失败时已写出错误响应。
func decodeJSON(w http.ResponseWriter, r *http.Request, v interface{}) error {
	if r.Body == nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少请求体")
		return errors.New("empty body")
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBody)
	dec := json.NewDecoder(r.Body)
	if err := dec.Decode(v); err != nil {
		if errors.Is(err, io.EOF) {
			// 允许空 body 的接口自行处理：这里返回哨兵错误交由调用方决定。
			return io.EOF
		}
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请求体不是合法 JSON")
		return err
	}
	return nil
}

// noContent 204 响应。
func noContent(w http.ResponseWriter) {
	w.WriteHeader(http.StatusNoContent)
}
