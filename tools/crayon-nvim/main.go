package main

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"strings"

	"samouly.fun/twig/crayon"
)

type request struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
	Ft   string `json:"ft"`
	Src  string `json:"src"`
}

type response struct {
	ID    int       `json:"id"`
	Lang  string    `json:"lang"`
	Lines [][][3]any `json:"lines"`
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
					if lang := detectLang(&req); lang != nil {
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
