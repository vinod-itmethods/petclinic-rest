package org.springframework.samples.petclinic.rest.controller;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.MediaType;
import org.springframework.samples.petclinic.model.PetType;
import org.springframework.samples.petclinic.model.Specialty;
import org.springframework.samples.petclinic.service.ClinicService;
import org.springframework.samples.petclinic.service.UserService;
import org.springframework.security.test.context.support.WithMockUser;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.context.WebApplicationContext;
import tools.jackson.databind.ObjectMapper;

import java.util.List;
import java.util.Map;

import static org.mockito.BDDMockito.given;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@WithMockUser(roles = {"ADMIN", "OWNER_ADMIN", "VET_ADMIN"})
class NamePatternValidationTests {

    @Autowired
    private WebApplicationContext context;

    @MockitoBean
    private ClinicService clinicService;

    @MockitoBean
    private UserService userService;

    private MockMvc mockMvc;

    @BeforeEach
    void setup() {
        mockMvc = MockMvcBuilders.webAppContextSetup(context).build();
    }

    static List<String> validNames() {
        return List.of("Chirurgie g\u00e9n\u00e9rale", "Guinea pig", "O'Brien-2", "\u732b\u0662", "A");
    }

    static List<String> invalidNames() {
        return List.of("surgery!!!", "cat<script>", "1cat", "-cat", "'cat", " cat", "cat_dog", "cat\n", "cat\t");
    }

    static List<String> invalidRoleNames() {
        return List.of("surgery!!!", "cat<script>", "1cat", "-cat", "'cat", " cat", "_ADMIN", "cat\n", "cat\t");
    }

    @ParameterizedTest
    @MethodSource("validNames")
    void shouldAcceptSpecialtyAndPetTypeNamesOnCreateAndUpdate(String name) throws Exception {
        Specialty specialty = new Specialty();
        specialty.setId(1);
        specialty.setName("radiology");
        given(clinicService.findSpecialtyById(1)).willReturn(specialty);
        PetType petType = new PetType();
        petType.setId(1);
        petType.setName("cat");
        given(clinicService.findPetTypeById(1)).willReturn(petType);

        String body = new ObjectMapper().writeValueAsString(Map.of("id", 1, "name", name));
        for (String path : List.of("/api/specialties", "/api/pettypes")) {
            mockMvc.perform(post(path).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isCreated());
            mockMvc.perform(put(path + "/1").contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isNoContent());
        }
    }

    @ParameterizedTest
    @MethodSource("invalidNames")
    void shouldRejectSpecialtyAndPetTypeNamesOnCreateAndUpdate(String name) throws Exception {
        String body = new ObjectMapper().writeValueAsString(Map.of("id", 1, "name", name));
        for (String path : List.of("/api/specialties", "/api/pettypes")) {
            mockMvc.perform(post(path).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isBadRequest());
            mockMvc.perform(put(path + "/1").contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isBadRequest());
        }
        verifyNoInteractions(clinicService);
    }

    @ParameterizedTest
    @MethodSource("validNames")
    @ValueSource(strings = {"OWNER_ADMIN", "VET_ADMIN", "ROLE_ADMIN", "ROLE_OWNER_ADMIN", "ROLE_VET_ADMIN"})
    void shouldAcceptRoleNamesWhenCreatingUser(String name) throws Exception {
        mockMvc.perform(post("/api/users").contentType(MediaType.APPLICATION_JSON).content(userWithRole(name)))
            .andExpect(status().isCreated());
    }

    @ParameterizedTest
    @MethodSource("invalidRoleNames")
    void shouldRejectRoleNamesWhenCreatingUser(String name) throws Exception {
        mockMvc.perform(post("/api/users").contentType(MediaType.APPLICATION_JSON).content(userWithRole(name)))
            .andExpect(status().isBadRequest());
        verifyNoInteractions(userService);
    }

    private String userWithRole(String name) {
        return new ObjectMapper().writeValueAsString(Map.of(
            "username", "username", "password", "password", "enabled", true,
            "roles", List.of(Map.of("name", name))));
    }
}
