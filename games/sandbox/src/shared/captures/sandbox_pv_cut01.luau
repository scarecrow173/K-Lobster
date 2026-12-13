--!strict

return {
	sceneId = "sandbox_pv_cut01",
	duration = 5,
	prerollSeconds = 0.2,
	postrollSeconds = 0.5,
	cameraSpline = {
		{
			time = 0,
			position = { 10, 4, 0 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 0.625,
			position = { 7.071, 4, 7.071 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 1.25,
			position = { 0, 4, 10 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 1.875,
			position = { -7.071, 4, 7.071 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 2.5,
			position = { -10, 4, 0 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 3.125,
			position = { -7.071, 4, -7.071 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 3.75,
			position = { 0, 4, -10 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 4.375,
			position = { 7.071, 4, -7.071 },
			lookAt = { 0, 0.5, 0 },
		},
		{
			time = 5,
			position = { 10, 4, 0 },
			lookAt = { 0, 0.5, 0 },
		},
	},
}
