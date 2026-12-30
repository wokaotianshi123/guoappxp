package core

import (
	"testing"
)

func TestParseAudiobookTextKeepsCommentedParagraphs(t *testing.T) {
	document := `<p>{!--PGC_VOICE--}<span class="asr" start_time="1250">第一句</span><span start_time="2400">第二句</span></p>` +
		`<p>{!--META_ONLY--}</p>` +
		`<p>{!--X--}普通段落&nbsp;文本</p>`
	paragraphs := parseAudiobookText(document)
	if len(paragraphs) != 2 {
		t.Fatalf("expected 2 paragraphs, got %d", len(paragraphs))
	}
	if paragraphs[0].Text != "第一句第二句" || paragraphs[0].Start != 1.25 {
		t.Fatalf("unexpected first paragraph: %+v", paragraphs[0])
	}
	if len(paragraphs[0].Segments) != 2 || paragraphs[0].Segments[1].Start != 2.4 {
		t.Fatalf("unexpected segments: %+v", paragraphs[0].Segments)
	}
	if paragraphs[1].Text != "普通段落 文本" || paragraphs[1].Start != -1 {
		t.Fatalf("unexpected second paragraph: %+v", paragraphs[1])
	}
}
