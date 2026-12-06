package connector

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"sort"
	"strconv"
	"time"
)

var errDeadline = context.DeadlineExceeded

func contextWithTimeout(r *http.Request, d time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(r.Context(), d)
}

func sortStrings(s []string) { sort.Strings(s) }

// readLimited reads at most limit bytes of the response body and closes it.
func readLimited(resp *http.Response, limit int64) ([]byte, error) {
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, errors.New("response too large")
	}
	return data, nil
}

// setUpstreamHeaders sets the only headers sent upstream. Nothing from the TTS request
// is copied, so TTS cannot add or replace credentials or route the request.
func (s *Server) setUpstreamHeaders(req *http.Request, def ProviderDef, key string) {
	req.Header = http.Header{}
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "meeplemesh-connector/"+s.version)
	for k, v := range def.Headers {
		req.Header.Set(k, v)
	}
}

// handleChat forwards one OpenAI-compatible chat completion to the provider configured in
// the Connector. The path may name a provider (/p/<id>/v1/...) but only one that is set
// up on the settings page; the upstream address always comes from the Connector.
func (s *Server) handleChat(w http.ResponseWriter, r *http.Request) {
	started := s.now()
	id := r.PathValue("provider")
	set, def, key, status, code, msg := s.providerFor(id)
	if id == "" {
		id = set.DefaultProvider
	}
	if status != 0 {
		s.log.Printf("chat provider=%s refused=%s", id, code)
		writeError(w, status, code, msg)
		return
	}

	if mt, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || mt != "application/json" {
		writeError(w, http.StatusUnsupportedMediaType, "bad_content_type", "Send the request as application/json.")
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, MaxRequestBody))
	if err != nil {
		writeError(w, http.StatusRequestEntityTooLarge, "too_large", "The request is too large for the MeepleMesh Connector.")
		return
	}
	body, model, problem := normaliseChatBody(raw, set.Providers[id].DefaultModel)
	if problem != "" {
		s.log.Printf("chat provider=%s refused=malformed", id)
		writeError(w, http.StatusBadRequest, "malformed_request", problem)
		return
	}

	if err := s.usage.Reserve(set); err != nil {
		var ce *CapError
		if errors.As(err, &ce) {
			s.log.Printf("chat provider=%s refused=cap_%s", id, ce.Which)
			writeError(w, http.StatusTooManyRequests, "meeplemesh_cap_reached", ce.Error())
			return
		}
	}

	timeout := time.Duration(set.TimeoutSeconds) * time.Second
	ctx, cancel := contextWithTimeout(r, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.upstreamBase(set, id)+"/chat/completions", bytes.NewReader(body))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "bad_upstream", "The provider address is not valid. Check the Connector settings.")
		return
	}
	s.setUpstreamHeaders(req, def, key)
	req.Header.Set("Content-Type", "application/json")

	resp, err := s.client.Do(req)
	elapsed := s.now().Sub(started).Milliseconds()
	if err != nil {
		if isTimeout(err) || errors.Is(ctx.Err(), context.DeadlineExceeded) {
			s.setProblem(id, "timeout")
			s.log.Printf("chat provider=%s model=%s result=timeout ms=%d", id, model, elapsed)
			writeError(w, http.StatusGatewayTimeout, "upstream_timeout",
				def.Label+" did not answer within "+strconv.Itoa(set.TimeoutSeconds)+" seconds (the Connector's timeout).")
			return
		}
		s.setProblem(id, "unreachable")
		s.log.Printf("chat provider=%s model=%s result=unreachable ms=%d", id, model, elapsed)
		writeError(w, http.StatusBadGateway, "upstream_unreachable",
			"The MeepleMesh Connector could not reach "+def.Label+". Check your internet connection.")
		return
	}
	respBody, err := readLimited(resp, MaxUpstreamBody)
	if err != nil {
		s.log.Printf("chat provider=%s model=%s result=bad_response status=%d", id, model, resp.StatusCode)
		writeError(w, http.StatusBadGateway, "upstream_bad_response", def.Label+" sent a reply the Connector could not read.")
		return
	}
	s.log.Printf("chat provider=%s model=%s status=%d ms=%d bytes=%d", id, model, resp.StatusCode, s.now().Sub(started).Milliseconds(), len(respBody))

	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		// The provider's own message may quote part of the key: replace it.
		s.setProblem(id, "key_rejected")
		writeError(w, http.StatusUnauthorized, "upstream_auth",
			def.Label+" rejected the API key saved in the MeepleMesh Connector. Paste a new key on its settings page.")
		return
	}
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		s.setProblem(id, "")
		var u struct {
			Usage struct {
				TotalTokens int `json:"total_tokens"`
			} `json:"usage"`
		}
		if json.Unmarshal(respBody, &u) == nil {
			s.usage.AddTokens(u.Usage.TotalTokens)
		}
	}
	ct := resp.Header.Get("Content-Type")
	if ct == "" {
		ct = "application/json"
	}
	w.Header().Set("Content-Type", ct)
	if ra := resp.Header.Get("Retry-After"); ra != "" {
		w.Header().Set("Retry-After", ra)
	}
	w.WriteHeader(resp.StatusCode)
	_, _ = w.Write(s.red.Bytes(respBody))
}

// normaliseChatBody checks a chat completion request and re-encodes it. It returns the
// body to forward, the model, or a plain-language problem.
func normaliseChatBody(raw []byte, defaultModel string) ([]byte, string, string) {
	var fields map[string]json.RawMessage
	dec := json.NewDecoder(bytes.NewReader(raw))
	if err := dec.Decode(&fields); err != nil || fields == nil {
		return nil, "", "The request is not a JSON object."
	}
	if dec.More() {
		return nil, "", "The request has extra data after the JSON object."
	}
	var messages []json.RawMessage
	if m, ok := fields["messages"]; !ok || json.Unmarshal(m, &messages) != nil || len(messages) == 0 {
		return nil, "", "The request needs a non-empty \"messages\" list."
	}
	for _, m := range messages {
		var obj map[string]json.RawMessage
		if json.Unmarshal(m, &obj) != nil || obj == nil {
			return nil, "", "Each message must be a JSON object."
		}
	}
	model := ""
	if m, ok := fields["model"]; ok && string(m) != "null" {
		if json.Unmarshal(m, &model) != nil {
			return nil, "", "\"model\" must be text."
		}
	}
	if model == "" {
		model = defaultModel
	}
	if model == "" {
		return nil, "", "No model was given and the Connector has no default model for this provider."
	}
	if v, err := ValidateModel(model); err != nil || v != model {
		return nil, "", "The model name is not valid."
	}
	fields["model"], _ = json.Marshal(model)
	if st, ok := fields["stream"]; ok {
		var stream bool
		if json.Unmarshal(st, &stream) != nil {
			return nil, "", "\"stream\" must be true or false."
		}
		if stream {
			return nil, "", "Streaming is not supported by the MeepleMesh Connector."
		}
	}
	out, err := json.Marshal(fields)
	if err != nil {
		return nil, "", "The request could not be encoded."
	}
	return out, model, ""
}
