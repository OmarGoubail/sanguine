package syncclient

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// A list, its decisions and the undo receipt must all belong to the same pairing.
// No token or server-provided route crosses the UI boundary.
type ReviewOwner struct{ identity [32]byte }

func reviewCredentials(root string) (device, error) {
	dir := filepath.Join(root, "blood-access")
	if info, err := os.Lstat(dir); err == nil {
		if !info.IsDir() || info.Mode().Perm()&0077 != 0 {
			return device{}, errors.New("The access folder must be private (mode 700).")
		}
	} else if !os.IsNotExist(err) {
		return device{}, err
	}
	d, err := credentials(dir)
	if err != nil {
		return device{}, err
	}
	if d.Role == "reader" {
		return device{}, errors.New("This device is paired as a reader. Only owners can review library drafts.")
	}
	if d.Role != "owner" || d.Token == "" {
		return device{}, errors.New("Pair as an owner in Devices to review library drafts.")
	}
	return d, nil
}

func OwnerForReview(root string) (ReviewOwner, error) {
	d, err := reviewCredentials(root)
	if err != nil {
		return ReviewOwner{}, err
	}
	return ownerOf(d), nil
}

func ownerOf(d device) ReviewOwner {
	data, _ := json.Marshal([]string{d.Origins[0], d.Pin, d.Token})
	return ReviewOwner{sha256.Sum256(data)}
}

type ReviewDraft struct {
	ID, DraftID, Agent, AgentName, Status string
	Book                                  int64
	Spec, Path                            json.RawMessage
	Digest, Title                         string   `json:"-"`
	Authors                               []string `json:"-"`
}

type JacketChoice struct {
	Draft  string `json:"draft"`
	Action string `json:"action"`
}

type ReviewRequest struct {
	Kind, Status     string
	Choices          []JacketChoice
	DecisionID, Undo string
	Original         int64
}

type ReviewReply struct {
	Drafts     []ReviewDraft
	DecisionID string
	Untouched  []int64
}

func (owner ReviewOwner) Run(root string, q ReviewRequest) (ReviewReply, error) {
	var result ReviewReply
	d, err := reviewCredentials(root)
	if err != nil {
		return result, err
	}
	if ownerOf(d) != owner {
		return result, errors.New("Pairing changed. Refresh drafts.")
	}
	c, err := connect(d.Origins[0], d.Pin, d.Token)
	if err != nil {
		return result, err
	}
	defer c.client.CloseIdleConnections()
	if q.Original > 0 {
		_, err = c.call("PUT", fmt.Sprintf("/v1/books/%d/jacket", q.Original), object{"draft": nil}, nil)
		return result, err
	}
	if q.Undo != "" || len(q.Choices) > 0 {
		id, path, body := q.DecisionID, "/v1/jackets/decisions", object{"decisionID": q.DecisionID, "items": q.Choices}
		if q.Undo != "" {
			id, path, body = q.Undo, path+"/"+q.Undo+"/undo", object{}
		}
		if !uuid.MatchString(id) || len(q.Choices) > 200 {
			return result, errors.New("Invalid jacket decision.")
		}
		var receipt struct {
			DecisionID string
			Untouched  []int64
		}
		if _, err = c.call("POST", path, body, &receipt); err != nil {
			return result, err
		}
		if receipt.DecisionID != id {
			return result, badReply
		}
		result.DecisionID, result.Untouched = id, receipt.Untouched
		return result, nil
	}
	if q.Kind != "jackets" && q.Kind != "paths" || q.Status != "pending" && q.Status != "accepted" && q.Status != "skipped" {
		return result, badReply
	}
	books := map[int64]book{}
	if q.Kind == "jackets" {
		for {
			var page struct {
				Items         []book
				Total, Offset int
			}
			if _, err = c.call("GET", fmt.Sprintf("/v1/books?limit=100&offset=%d", len(books)), nil, &page); err != nil {
				return result, err
			}
			if page.Items == nil || page.Offset != len(books) || page.Total > 100000 || len(page.Items) > 100 {
				return result, badReply
			}
			for _, b := range page.Items {
				if b.ID <= 0 || books[b.ID].ID != 0 || !digest.MatchString(b.Digest) {
					return result, badReply
				}
				books[b.ID] = b
			}
			if len(books) == page.Total {
				break
			}
			if len(page.Items) == 0 || len(books) > page.Total {
				return result, badReply
			}
		}
	}
	seen := map[string]bool{}
	for len(result.Drafts) < 10000 {
		var page struct{ Drafts []ReviewDraft }
		path := fmt.Sprintf("/v1/%s/drafts?status=%s&offset=%d", q.Kind, q.Status, len(result.Drafts))
		if _, err = c.call("GET", path, nil, &page); err != nil {
			return result, err
		}
		if page.Drafts == nil || len(page.Drafts) > 100 {
			return result, badReply
		}
		for _, item := range page.Drafts {
			if item.ID == "" || seen[item.ID] || item.Status != q.Status || item.Agent == "" {
				return result, badReply
			}
			seen[item.ID] = true
			item.AgentName = clean(item.AgentName)
			if item.AgentName == "" {
				item.AgentName = "Agent"
			}
			if q.Kind == "jackets" {
				b := books[item.Book]
				item.Digest, item.Title = b.Digest, clean(b.Title)
				for _, author := range b.Authors {
					item.Authors = append(item.Authors, clean(author))
				}
			}
			result.Drafts = append(result.Drafts, item)
		}
		if len(page.Drafts) < 100 {
			return result, nil
		}
	}
	return result, badReply
}
