package agent

import (
	"context"

	"github.com/Autumn-27/artex/db"
)

// FindingRecorder is injected by the host; agents never synthesize or copy
// evidence bodies themselves. Its implementation owns the atomic write.
type FindingRecorder interface {
	Record(context.Context, db.RecordFindingInput, []db.TrafficRef) (*db.RecordedFinding, error)
}

// Tool-use guidance is appended without replacing the user's editable prompt.
// It does not require capture or claim that unavailable traffic tools exist.
const findingTrafficGuidance = "\n\n**Доказательство трафика уязвимости (опционально)**：при вызове report_finding для передачи уязвимости，если есть просмотренные и подтверждённые HTTP-запросы/ответы, поддерживающие вывод об уязвимости，можно использовать traffic_refs в порядке воспроизведения, привязывая реальные ID；доменные имена и временные метки используются только как кандидаты для фильтрации, без предположений о связанностиTCP и другие не-HTTP уязвимости, не собранные или без точного совпадения, исключаются (пропускаются) или передаются []，в evidence сохраняются вывод команд, логи и другие проверяемые доказательства, рекомендуется указать причину отсутствия привязкине следует угадывать ID, а также не следует повторять probe только для дополнения пакета."

func (t *ToolSet) SetFindingRecorder(r FindingRecorder)   { t.findingRecorder = r }
func (w *Worker) SetFindingRecorder(r FindingRecorder)    { w.findingRecorder = r }
func (p *Planner) SetFindingRecorder(r FindingRecorder)   { p.findingRecorder = r }
func (m *MainAgent) SetFindingRecorder(r FindingRecorder) { m.findingRecorder = r }
