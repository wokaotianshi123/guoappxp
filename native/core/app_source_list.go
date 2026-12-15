package core

type nativeSourceInfo struct {
	ID               string     `json:"id"`
	Name             string     `json:"name"`
	Description      string     `json:"description"`
	Group            string     `json:"group"`
	GroupName        string     `json:"groupName"`
	Category         string     `json:"category"`
	EntryName        string     `json:"entryName"`
	Available        bool       `json:"available"`
	Search           bool       `json:"search"`
	SearchCategories []Category `json:"searchCategories,omitempty"`
	Suggestions      bool       `json:"suggestions"`
	Recommendations  bool       `json:"recommendations"`
	Danmaku          bool       `json:"danmaku"`
	Devices          bool       `json:"devices"`
	Account          bool       `json:"account"`
	Metadata         bool       `json:"metadata"`
	Adult            bool       `json:"adult"`
	VIPPrompt        bool       `json:"vipPrompt"`
	// Module 为真表示这个源由站源模块提供（不是编进包里的）。前端据此把模块源
	// 当成「谁用谁配」的本机内容，不参与用户级源权限判定。
	Module bool `json:"module"`
}

func (engine *nativeEngine) sourceList() []nativeSourceInfo {
	registered := registeredDescriptors()
	list := make([]nativeSourceInfo, 0, len(registered))
	for _, descriptor := range registered {
		id := descriptor.ID
		p, ok := engine.downloader.provider(id)
		if !ok {
			continue
		}
		info := nativeSourceInfo{
			ID: id, Name: descriptor.Name, Description: descriptor.Description,
			Group: descriptor.Group, GroupName: descriptor.GroupName, Category: descriptor.Category,
			EntryName: descriptor.EntryName,
			Available: nativeSourceAvailable(id), VIPPrompt: !descriptor.SkipVIPPrompt, Adult: descriptor.Adult,
			Module: nativeModuleSource(id),
		}
		_, search := providerAs[Searcher](p)
		_, warningSearch := providerAs[WarningSearcher](p)
		_, categorySearch := providerAs[CategorySearcher](p)
		info.Search = search || warningSearch || categorySearch
		if info.Search && len(descriptor.SearchCategories) > 0 {
			info.SearchCategories = append([]Category(nil), descriptor.SearchCategories...)
		}
		_, info.Suggestions = providerAs[Suggester](p)
		_, info.Recommendations = providerAs[Recommender](p)
		_, info.Danmaku = providerAs[DanmakuProvider](p)
		_, info.Devices = providerAs[DeviceProvider](p)
		_, info.Account = providerAs[AccountProvider](p)
		_, info.Metadata = providerAs[MetadataEnricher](p)
		list = append(list, info)
	}
	return list
}
