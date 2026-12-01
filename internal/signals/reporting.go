// Package signals defines anticipation qualification, measurement, lifecycle, and reporting rules.
//
// focodebase/fobackend/internal/signals/reporting.go
package signals

import (
    "errors"
    "time"
)

// CanonicalWindow is a half-open completed calendar window. Reporting cadence
// is platform-owned: daily in Validation, weekly in Cultivation. A merchant
// calendar changes boundaries/timezone, never that lifecycle cadence.
func CanonicalWindow(at time.Time, phase Phase) (time.Time,time.Time,error) {
    return CalendarWindow(at,phase,time.UTC,time.Monday)
}

func CalendarWindow(at time.Time, phase Phase, zone *time.Location, weekStart time.Weekday) (time.Time,time.Time,error) {
    if at.IsZero() || zone==nil || weekStart<time.Sunday || weekStart>time.Saturday || (phase!=Validation && phase!=Cultivation) { return time.Time{},time.Time{},errors.New("invalid reporting calendar") }
    local:=at.In(zone)
    end:=time.Date(local.Year(),local.Month(),local.Day(),0,0,0,0,zone)
    days:=1
    if phase==Cultivation {end=end.AddDate(0,0,-(int(end.Weekday())-int(weekStart)+7)%7);days=7}
    return end.AddDate(0,0,-days).UTC(),end.UTC(),nil
}

// ReleasableBreakdown is deliberately conservative: if any cell is too small,
// withhold the entire breakdown, including derived percentages. Respondents
// must be deduplicated across cells by the measurement layer. This function
// is not a substitute for access, filter, export, or differencing safeguards.
func ReleasableBreakdown(distinctRespondents int, cells []int) bool {
    if distinctRespondents<20 || len(cells)==0 {return false}
    total:=0
    for _,count:=range cells {
        if count<10 || count>distinctRespondents-total {return false}
        total+=count
    }
    return total==distinctRespondents
}
