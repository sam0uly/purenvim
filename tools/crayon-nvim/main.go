package main

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"strings"

	"samouly.fun/twig/crayon"
	"samouly.fun/twig/crayon/diff"
)

type diffEntry struct {
	Kind  string `json:"kind"`
	Src   string `json:"src"`
	Reset bool   `json:"reset,omitempty"`
}

type request struct {
	ID   int         `json:"id"`
	Name string      `json:"name"`
	Ft   string      `json:"ft"`
	Src  string      `json:"src"`
	Diff []diffEntry `json:"diff"`
}

type response struct {
	ID    int         `json:"id"`
	Lang  string      `json:"lang"`
	Lines [][][3]any  `json:"lines"`
}

func firstLineOf(s string) string {
	if nl := strings.IndexByte(s, '\n'); nl >= 0 {
		s = s[:nl]
	}
	return strings.TrimSuffix(s, "\r")
}

func detectLang(req *request) *crayon.Language {
	if req.Ft != "" {
		if l := crayon.Lookup(req.Ft); l != nil {
			return l
		}
	}
	if req.Name != "" || req.Src != "" {
		if l := crayon.DetectContent(req.Name, req.Src); l != nil {
			return l
		}
		if l := crayon.Detect(req.Name, firstLineOf(req.Src)); l != nil {
			return l
		}
	}
	return nil
}

func detectDiffLang(req *request) *crayon.Language {
	if l := detectLang(req); l != nil {
		return l
	}
	var head strings.Builder
	for _, e := range req.Diff {
		if e.Src != "" {
			head.WriteString(e.Src)
			head.WriteByte('\n')
			if head.Len() > 4096 {
				break
			}
		}
	}
	if head.Len() > 0 {
		if l := crayon.DetectContent(req.Name, head.String()); l != nil {
			return l
		}
	}
	return nil
}

func unpackTokens(dst [][3]any, toks []crayon.Token) [][3]any {
	for _, tok := range toks {
		s, e, cls := tok.Unpack()
		if cls == crayon.Plain || e <= s {
			continue
		}
		dst = append(dst, [3]any{s, e, cls.String()})
	}
	return dst
}

func tokenizeDiff(lang *crayon.Language, entries []diffEntry) [][][3]any {
	b := diff.NewBuilder(lang)
	if b == nil {
		return nil
	}
	b.SetMaxLineBytes(2048)
	oldLine, newLine := 0, 0
	for _, e := range entries {
		if e.Reset {
			b.Reset()
		}
		switch e.Kind {
		case "del":
			oldLine++
			b.Old(e.Src, oldLine)
		case "add":
			newLine++
			b.New(e.Src, newLine)
		default:
			oldLine++
			newLine++
			b.Context(e.Src, oldLine, newLine)
		}
	}
	idx := b.Build()
	if idx == nil {
		return nil
	}
	out := make([][][3]any, len(entries))
	oldLine, newLine = 0, 0
	for i, e := range entries {
		var toks []crayon.Token
		switch e.Kind {
		case "del":
			oldLine++
			toks = idx.Old(oldLine)
		case "add":
			newLine++
			toks = idx.New(newLine)
		default:
			oldLine++
			newLine++
			toks = idx.New(newLine)
		}
		row := unpackTokens(make([][3]any, 0, len(toks)), toks)
		if len(row) > 0 {
			out[i] = row
		}
	}
	return out
}

func main() {
	reader := bufio.NewReaderSize(os.Stdin, 256*1024)
	writer := bufio.NewWriterSize(os.Stdout, 256*1024)
	enc := json.NewEncoder(writer)
	enc.SetEscapeHTML(false)

	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			trimmed := strings.TrimSpace(string(line))
			if trimmed != "" {
				var req request
				if jerr := json.Unmarshal([]byte(trimmed), &req); jerr == nil {
					resp := response{ID: req.ID}
					if len(req.Diff) > 0 {
						if lang := detectDiffLang(&req); lang != nil {
							resp.Lang = lang.Name()
							resp.Lines = tokenizeDiff(lang, req.Diff)
						}
					} else if lang := detectLang(&req); lang != nil {
						resp.Lang = lang.Name()
						tokenized := crayon.Tokenize(lang, req.Src)
						out := make([][][3]any, len(tokenized))
						for i, spans := range tokenized {
							if len(spans) == 0 {
								continue
							}
							row := make([][3]any, 0, len(spans))
							for _, sp := range spans {
								if sp.Class == crayon.Plain || sp.End <= sp.Start {
									continue
								}
								row = append(row, [3]any{sp.Start, sp.End, sp.Class.String()})
							}
							if len(row) > 0 {
								out[i] = row
							}
						}
						resp.Lines = out
					}
					_ = enc.Encode(&resp)
					_ = writer.Flush()
				}
			}
		}
		if err != nil {
			if err == io.EOF {
				return
			}
			return
		}
	}
}
