#if DEBUG
  // Every request, one per line, as the app sent it before practice sharing went.
  // swiftlint:disable line_length
  extension SharedLogRequestsTests {
    private static let recover =
      #"POST rpc/membership_for_caregiver {"caregiver_id":"ID1U","practice":false}"#
    private static let status =
      #"POST rpc/membership_status {"log_id":"ID2U","practice":false}"#
    private static let roster =
      #"POST rpc/log_roster {"log_id":"ID2U","practice":false}"#
    private static let member =
      #"GET members caregiver_id=eq.ID3U&log_id=eq.ID2U&logs.practice=eq.false&select=caregiver_id,logs!inner(practice)&status=eq.active&user_id=eq.ID4U"#
    private static let newest =
      #"GET events limit=1&log_id=eq.ID2U&order=created_at.desc.nullslast,id.desc.nullslast&select=id,line,log_id,created_at"#
    private static let details =
      #"GET birth_details log_id=eq.ID2U&select=*"#

    static let create = #"""
      \#(recover)
      POST rpc/create_log {"caregiver_id":"ID1U","display_name":"Robin","practice":false}
      \#(recover)
      \#(status)
      \#(status)
      \#(roster)
      \#(status)
      POST rpc/members_on_several_devices {"log_id":"ID2U","practice":false}
      POST rpc/create_invite {"log_id":"ID2U","practice":false}
      """#

    static let firstPass = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":null},"hlc_c":0,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":null,\"hlc\":[MS,0],\"id\":\"ID5\",\"type\":\"bottle\",\"v\":2}"],"log_id":"ID2U","seen":null}
      GET events id=in.(ID5U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID5U"},"hlc_c":1,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#

    static let log = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"diaper":{"at_ms":MS,"kind":"wet"},"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"diaper":"wet","kind":"diaper"},{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":1},"last_diaper_at_ms":MS,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID5U"},"hlc_c":2,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":\"ID3\",\"diaper\":\"wet\",\"hlc\":[MS,1],\"id\":\"ID6\",\"type\":\"diaper\",\"v\":2}"],"log_id":"ID2U","seen":"ID5U"}
      GET events id=in.(ID6U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&or=(created_at.gt.TIME,and(created_at.eq.TIME,id.gt.ID5U))&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"diaper":{"at_ms":MS,"kind":"wet"},"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"diaper":"wet","kind":"diaper"},{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":1},"last_diaper_at_ms":MS,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID6U"},"hlc_c":2,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#

    static let edit = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"diaper":{"at_ms":MS,"kind":"dirty"},"dirty":1,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"diaper":"dirty","kind":"diaper"},{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":MS,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID6U"},"hlc_c":3,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":\"ID3\",\"entry\":\"ID6\",\"hlc\":[MS,2],\"id\":\"ID7\",\"observed\":[],\"replacement\":{\"at\":MS,\"diaper\":\"dirty\",\"kind\":\"diaper\"},\"type\":\"correction\",\"v\":2}"],"log_id":"ID2U","seen":"ID6U"}
      GET events id=in.(ID7U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&or=(created_at.gt.TIME,and(created_at.eq.TIME,id.gt.ID6U))&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"diaper":{"at_ms":MS,"kind":"dirty"},"dirty":1,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"diaper":"dirty","kind":"diaper"},{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":MS,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID7U"},"hlc_c":3,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#

    static let delete = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID7U"},"hlc_c":4,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":\"ID3\",\"entry\":\"ID6\",\"hlc\":[MS,3],\"id\":\"ID8\",\"observed\":[],\"replacement\":null,\"type\":\"correction\",\"v\":2}"],"log_id":"ID2U","seen":"ID7U"}
      GET events id=in.(ID8U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&or=(created_at.gt.TIME,and(created_at.eq.TIME,id.gt.ID7U))&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID8U"},"hlc_c":4,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#

    static let start = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      \#(details)
      """#

    static let stop = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"nursing","side":"left"},"feeds":2,"marks":[{"at_ms":MS,"kind":"bottle","ml":0},{"at_ms":MS,"kind":"nursing","side":"left"}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID8U"},"hlc_c":5,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":\"ID3\",\"hlc\":[MS,4],\"id\":\"ID9\",\"side\":\"left\",\"type\":\"nursingStart\",\"v\":2}","{\"at\":MS,\"by\":\"ID3\",\"hlc\":[MS,5],\"id\":\"ID10\",\"start\":\"ID9\",\"type\":\"nursingStop\",\"v\":2}"],"log_id":"ID2U","seen":"ID8U"}
      GET events id=in.(ID9U,ID10U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&or=(created_at.gt.TIME,and(created_at.eq.TIME,id.gt.ID8U))&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"nursing","side":"left"},"feeds":2,"marks":[{"at_ms":MS,"kind":"bottle","ml":0},{"at_ms":MS,"kind":"nursing","side":"left"}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID10U"},"hlc_c":6,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#

    static let birthDate = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      \#(details)
      \#(member)
      POST rpc/put_birth_details {"changes":{"birth_date":{"counter":0,"id":"ID11U","seen":[],"value":"2026-01-02","wall":MS}},"log_id":"ID2U"}
      """#

    static let join = #"""
      POST rpc/account_logs {"practice":false}
      POST rpc/invite_member_name {"code":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","practice":false}
      \#(recover)
      POST rpc/accept_invite {"caregiver_id":"ID1U","code":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","display_name":"Sage","practice":false}
      \#(recover)
      \#(status)
      \#(status)
      \#(roster)
      """#

    static let add = #"""
      \#(status)
      \#(status)
      \#(newest)
      \#(status)
      \#(recover)
      \#(status)
      \#(roster)
      """#

    static let joinedPass = #"""
      \#(status)
      \#(member)
      \#(newest)
      \#(member)
      POST rpc/add_events {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":null},"hlc_c":0,"hlc_w":MS,"lines":["{\"at\":MS,\"by\":null,\"hlc\":[MS,0],\"id\":\"ID5\",\"type\":\"bottle\",\"v\":2}"],"log_id":"ID2U","seen":null}
      GET events id=in.(ID5U)&log_id=eq.ID2U&select=id,line,log_id,created_at
      \#(member)
      \#(newest)
      GET events created_at=lte.TIME&limit=500&log_id=eq.ID2U&order=created_at.asc.nullslast,id.asc.nullslast&select=id,line,log_id,created_at
      \#(member)
      POST rpc/put_summary {"fields":{"content":{"bottle_ml":0,"complete":true,"day_ms":MS,"dirty":0,"feed":{"at_ms":MS,"kind":"bottle"},"feeds":1,"marks":[{"at_ms":MS,"kind":"bottle","ml":0}],"since_ms":MS,"wet":0},"last_diaper_at_ms":null,"last_feed_at_ms":MS,"nursing_by":null,"nursing_since_ms":null,"through":"ID5U"},"hlc_c":1,"hlc_w":MS,"log_id":"ID2U"}
      \#(member)
      \#(details)
      """#
  }
// swiftlint:enable line_length
#endif
